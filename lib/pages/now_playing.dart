import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/widgets.dart' hide RepeatMode;
import 'package:flutter_svg/flutter_svg.dart';

import '../cover_color.dart';
import '../lyrics/lyrics_share_card.dart';
import '../data.dart';
import '../l10n/l10n.dart';
import '../lyrics/lyrics_models.dart' as lm;
import '../menus.dart';
import '../music/models.dart' as m;
import '../shell.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'comments.dart';
import 'common.dart' show RoundBtn, askName;
import 'links.dart';
import 'lyrics_geometry.dart';

class NowPlayingPage extends StatefulWidget {
  const NowPlayingPage({super.key});

  @override
  State<NowPlayingPage> createState() => _NowPlayingPageState();
}

class _NowPlayingPageState extends State<NowPlayingPage> {
  final ValueNotifier<bool> _controlsVisible = ValueNotifier(true);
  Timer? _hideTimer;
  Timer? _lyricHideTimer;
  bool _lyricAutoHideActive = false;

  static Duration controlsRestDelay = const Duration(seconds: 3);
  static Duration controlsFadeDuration = const Duration(milliseconds: 240);

  @override
  void initState() {
    super.initState();
    windowFullScreen.addListener(_onFullScreenChanged);
    _onFullScreenChanged();
  }

  void _onFullScreenChanged() {
    if (!windowFullScreen.value) {
      _hideTimer?.cancel();
      _controlsVisible.value = true;
    } else {
      _armHide();
    }
  }

  void _armHide() {
    _hideTimer?.cancel();
    _controlsVisible.value = true;
    _hideTimer = Timer(controlsRestDelay, () {
      if (mounted && windowFullScreen.value) {
        _controlsVisible.value = false;
      }
    });
  }

  void _wake() {
    if (windowFullScreen.value) {
      if (!_controlsVisible.value) _controlsVisible.value = true;
      _armHide();
      return;
    }
    if (_lyricAutoHideActive) {
      if (!_controlsVisible.value) _controlsVisible.value = true;
      _armLyricHide();
    }
  }

  void _armLyricHide() {
    _lyricHideTimer?.cancel();
    _controlsVisible.value = true;
    _lyricHideTimer = Timer(const Duration(seconds: 10), () {
      if (mounted && _lyricAutoHideActive) _controlsVisible.value = false;
    });
  }

  void _syncLyricAutoHide(AppState app, {required bool lyricsTab}) {
    final want = app.lyricAutoHide && lyricsTab && !windowFullScreen.value;
    if (want == _lyricAutoHideActive) return;
    _lyricAutoHideActive = want;
    if (want) {
      _armLyricHide();
    } else {
      _lyricHideTimer?.cancel();
      _lyricHideTimer = null;
      _controlsVisible.value = true;
    }
  }

  @override
  void dispose() {
    windowFullScreen.removeListener(_onFullScreenChanged);
    _hideTimer?.cancel();
    _lyricHideTimer?.cancel();
    _controlsVisible.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final t = app.track;
    final mv = t.mv;
    final hasAnyLyrics = app.hasLyrics || app.plainLyrics.isNotEmpty;

    // 源给不出相似歌曲（比如本地音乐）时没有这个标签，停在播放队列
    var tab = app.npTab;
    if (tab == NpTab.similar && !app.canSimilar) tab = NpTab.queue;
    if (tab == NpTab.comments && !app.canComments) tab = NpTab.queue;
    if (mv && tab == NpTab.lyrics) tab = NpTab.queue;
    final big =
        tab == NpTab.lyrics && !hasAnyLyrics && !app.lyricsLoading && !mv;
    _syncLyricAutoHide(
      app,
      lyricsTab: tab == NpTab.lyrics && !big && !mv,
    );

    // 只切换下面的内容；上面的歌曲信息不参与切换，免得两份叠在一起闪
    final Widget body;
    if (big) {
      body = _BigInfo(key: ValueKey('big-${t.key}'), track: t);
    } else if (tab == NpTab.lyrics) {
      body = app.hasLyrics
          ? Stack(
              key: const ValueKey('lyrics'),
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 232),
                  // Keep lyric line motion repaint inside the lyrics viewport.
                  child: RepaintBoundary(child: _Lyrics()),
                ),
                Positioned(
                  top: 228,
                  right: 40,
                  child: _LyricsShareButton(),
                ),
              ],
            )
          : Padding(
              key: ValueKey('plain-${t.key}'),
              padding: const EdgeInsets.only(top: 232),
              child: _PlainLyrics(text: app.plainLyrics),
            );
    } else if (tab == NpTab.comments) {
      body = Padding(
        key: ValueKey('comments-${t.key}'),
        padding: const EdgeInsets.only(top: 228),
        child: CommentsPanel(track: t),
      );
    } else if (tab == NpTab.similar) {
      final list = app.similarTo(t);
      body = Padding(
        key: const ValueKey('similar'),
        padding: const EdgeInsets.only(top: 228),
        child: _NpList(
          label: context.l10n.npSimilarTo(t.title),
          items: list ?? const [],
          empty: list == null
              ? context.l10n.stateLoading
              : context.l10n.npNoSimilar,
          showDur: true,
          onTap: (i) => app.playTrack(list![i]),
        ),
      );
    } else {
      body = Padding(
        key: const ValueKey('queue'),
        padding: const EdgeInsets.only(top: 228),
        child: _QueuePanel(showDur: !mv),
      );
    }
    final left = Stack(
      fit: StackFit.expand,
      children: [
        AnimatedOpacity(
          opacity: big ? 0 : 1,
          duration: const Duration(milliseconds: 200),
          child: IgnorePointer(
            ignoring: big,
            child: Stack(children: [_TrackInfo(track: t)]),
          ),
        ),
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 260),
          // 先淡出旧的再淡入新的，不让两份内容半透明地叠在一起
          switchInCurve: const Interval(0.4, 1, curve: Curves.easeOutCubic),
          switchOutCurve: const Interval(0.4, 1, curve: Curves.easeInCubic),
          transitionBuilder: (c, a) => FadeTransition(opacity: a, child: c),
          layoutBuilder: (cur, prev) =>
              Stack(fit: StackFit.expand, children: [...prev, ?cur]),
          child: body,
        ),
      ],
    );

    // 背景固定使用当前歌曲封面的主色（切歌时 CoverTone 平滑过渡）
    return CoverTone(
      coverId: t.cover,
      // Same as Rewind's Library Stack background: straight RGB from the
      // color on screen, 1.2s, ease-in-ease-out (Curves.easeInOut is the
      // same cubic as CAMediaTimingFunction.easeInEaseOut)
      duration: const Duration(milliseconds: 1200),
      curve: Curves.easeInOut,
      builder: (context, pal) => ColoredBox(
        color: pal.deep,
        child: ClipRect(
          child: Listener(
            onPointerDown: (_) => _wake(),
            onPointerMove: (_) => _wake(),
            onPointerHover: (_) => _wake(),
            behavior: HitTestBehavior.translucent,
            child: LayoutBuilder(
              builder: (context, box) => Stack(
                children: [
                  // 右侧斜放的封面 / MV 画面（随窗口宽高缩放，不侵入左侧歌词区，垂直居中）
                  _Art(
                    track: t,
                    playing: app.playing,
                    back: app.skippedBack,
                    stageSize: box.biggest,
                  ),
                  // 顶部标题栏区域支持拖动窗口（放在 _TopBar 下层，避免影响按钮点击）
                  const Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    height: 80,
                    child: DragWindow(),
                  ),
                  Positioned(
                    left: 40,
                    top: 0,
                    bottom: 110,
                    width: 780,
                    child: left,
                  ),
                  _TopBar(visible: _controlsVisible),
                  Positioned(
                    left: 40,
                    right: 40,
                    bottom: 32,
                    height: 240,
                    child: TipScope(
                      child: _ControlsVisibility(
                        visible: _controlsVisible,
                        fadeDuration: controlsFadeDuration,
                        child: const _BottomBar(),
                      ),
                    ),
                  ),
                ],
              ),
            ), // LayoutBuilder
          ), // Listener
        ), // ClipRect
      ),
    );
  }
}

class _Art extends StatelessWidget {
  const _Art({
    required this.track,
    required this.playing,
    required this.back,
    required this.stageSize,
  });
  final Track track;
  final bool playing;

  /// The song was reached with "previous", so the cover change runs reversed.
  final bool back;
  final Size stageSize;

  // 左侧内容区（left: 40, width: 780）右侧边界 + 安全间距，避免旋转 6° 后压到歌词。
  static const _leftLimit = 856.0;
  static const _topSafe = 80.0;
  static const _bottomSafe = 110.0;
  static const _tiltRad = 6 * math.pi / 180;

  @override
  Widget build(BuildContext context) {
    final mv = track.mv;
    final cos6 = math.cos(_tiltRad);
    final sin6 = math.sin(_tiltRad);
    final availW = math.max(160.0, stageSize.width - _leftLimit);
    final availH = math.max(200.0, stageSize.height - _topSafe - _bottomSafe);
    final centerY = _topSafe + availH / 2;

    final double artW, artH, right;
    if (mv) {
      const bleedRatio = 60.0 / 720.0;
      const ratio = 16.0 / 9.0;
      final maxByW = availW / (0.5 - bleedRatio + 0.5 * (cos6 + sin6 / ratio));
      final maxByH = availH * 0.83 * ratio;
      artW = math.min(maxByW, maxByH).clamp(240.0, 1400.0);
      artH = artW / ratio;
      right = -(artW * bleedRatio);
    } else {
      const bleedRatio = 40.0 / 580.0;
      final maxByW = availW / (0.5 - bleedRatio + 0.5 * (cos6 + sin6));
      final maxByH = availH * 0.83;
      artW = math.min(maxByW, maxByH).clamp(200.0, 1200.0);
      artH = artW;
      right = -(artW * bleedRatio);
    }
    final top = centerY - artH / 2;
    final radius = (artH * (28.0 / 580.0)).clamp(20.0, 44.0);

    final Widget art = mv
        ? Tap(
            key: ValueKey('mv-${track.key}'),
            onDoubleTap: context.appRead.togglePlay,
            onMenu: (p) => showMenu(context, p, trackMenu(context, track)),
            builder: (_, h, _) => Container(
              width: artW,
              height: artH,
              decoration: ShapeDecoration(
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(radius),
                ),
                shadows: [
                  BoxShadow(
                    color: ba(0.5),
                    blurRadius: 60,
                    offset: const Offset(0, 30),
                    spreadRadius: -10,
                  ),
                ],
              ),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Cover(track.cover, w: artW, h: artH, r: radius),
                  IgnorePointer(
                    ignoring: !(h || !playing),
                    child: AnimatedOpacity(
                      duration: medium,
                      opacity: h || !playing ? 1 : 0,
                      child: Center(
                        child: Tap(
                          tip: playing
                              ? context.l10n.actionPause
                              : context.l10n.actionPlay,
                          tipOnCover: true,
                          onTap: context.appRead.togglePlay,
                          builder: (_, hh, p) => PressScale(
                            pressed: p,
                            hover: hh,
                            up: 1.06,
                            child: Container(
                              width: 72,
                              height: 72,
                              decoration: BoxDecoration(
                                color: ba(0.35),
                                shape: BoxShape.circle,
                              ),
                              alignment: Alignment.center,
                              child: Ico(
                                playing ? 'pause' : 'play',
                                size: 30,
                                color: white,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
        : Tap(
            key: ValueKey('cover-${track.cover}'),
            cursor: MouseCursor.defer,
            onMenu: (p) => showMenu(context, p, trackMenu(context, track)),
            builder: (_, _, _) => Container(
              width: artW,
              height: artH,
              decoration: ShapeDecoration(
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(radius),
                ),
                shadows: [
                  BoxShadow(
                    color: ba(0.5),
                    blurRadius: 60,
                    offset: const Offset(0, 30),
                    spreadRadius: -10,
                  ),
                ],
              ),
              child: Cover(track.cover, w: artW, h: artH, r: radius),
            ),
          );

    return Positioned(
      top: top,
      right: right,
      child: AnimatedScale(
        // 暂停时封面轻轻退后
        scale: playing ? 1 : 0.94,
        duration: const Duration(milliseconds: 700),
        curve: const SpringCurve(bounce: 0.15),
        child: _deckSwitcher(art, artW, back),
      ),
    );
  }

  /// Card deck. "Next" pulls the old cover off the top of the pile towards
  /// the bottom right, revealing the new one, which springs up from
  /// underneath. "Previous" is the reverse: the earlier cover flies back from
  /// the bottom right onto the pile, and the current one sinks away beneath
  /// it. Either way the two only overlap briefly, never side by side.
  static Widget _deckSwitcher(Widget art, double artW, bool back) {
    // Where a pulled-off cover rests: down and to the right, tilted further.
    final away = Offset(artW * 0.35, artW * 0.7);
    const awayTurn = 14 * math.pi / 180;

    Widget pulled(Widget? c, double p) => Opacity(
      opacity: 1 - ((p - 0.3) / 0.6).clamp(0.0, 1.0),
      child: Transform.translate(
        offset: away * p,
        child: Transform.rotate(angle: _tiltRad + awayTurn * p, child: c),
      ),
    );

    Widget underneath(Widget? c, double t, double opacity) => Opacity(
      opacity: opacity,
      child: Transform.rotate(
        angle: _tiltRad,
        child: Transform.scale(scale: 0.88 + 0.12 * t, child: c),
      ),
    );

    return AnimatedSwitcher(
      duration: Duration(milliseconds: back ? 600 : 760),
      reverseDuration: Duration(milliseconds: back ? 600 : 400),
      // Curves are applied in the builder so each direction gets its own timing.
      transitionBuilder: (c, a) => AnimatedBuilder(
        animation: a,
        child: c,
        builder: (_, cc) {
          // Outgoing children run their controller in reverse (1 → 0).
          final out = a.status == AnimationStatus.reverse;
          final v = out ? 1 - a.value : a.value;
          if (!back) {
            if (out) return pulled(cc, Curves.easeInOutCubic.transform(v));
            // Waits ~300ms until the outgoing cover is nearly gone, so the
            // two never visibly stack, then springs up from 0.88.
            final w = ((v - 0.4) / 0.6).clamp(0.0, 1.0);
            return underneath(
              cc,
              const SpringCurve(bounce: 0.12).transform(w),
              Curves.easeOut.transform((w / 0.35).clamp(0.0, 1.0)),
            );
          }
          if (out) {
            // Starts sinking to 0.88 and fading soon after the returning
            // cover sets off (~60ms) and is gone by ~360ms.
            final w = Curves.easeIn.transform(
              ((v - 0.1) / 0.5).clamp(0.0, 1.0),
            );
            return underneath(cc, 1 - w, 1 - w);
          }
          // Lands on the pile: fast, then easing to a stop. Given 520ms
          // (vs. 400ms for "next") because an ease-out covers most of its
          // distance early and would otherwise feel much quicker.
          final f = (v / (520 / 600)).clamp(0.0, 1.0);
          final t = Curves.easeOutCubic.transform(f);
          return Opacity(
            opacity: Curves.easeOut.transform((f / 0.25).clamp(0.0, 1.0)),
            child: Transform.translate(
              offset: away * (1 - t),
              child: Transform.rotate(
                angle: _tiltRad + awayTurn * (1 - t),
                child: cc,
              ),
            ),
          );
        },
      ),
      // The cover being pulled off, or the one flying back, is on top.
      layoutBuilder: (cur, prev) => Stack(
        alignment: Alignment.centerRight,
        children: back ? [...prev, ?cur] : [?cur, ...prev],
      ),
      child: art,
    );
  }
}

class _ControlsVisibility extends StatelessWidget {
  const _ControlsVisibility({
    required this.visible,
    required this.fadeDuration,
    required this.child,
  });

  final ValueListenable<bool> visible;
  final Duration fadeDuration;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: visible,
      builder: (_, shown, _) => AnimatedOpacity(
        opacity: shown ? 1 : 0,
        duration: fadeDuration,
        child: IgnorePointer(
          ignoring: !shown,
          child: ExcludeSemantics(excluding: !shown, child: child),
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.visible});

  final ValueListenable<bool> visible;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final t = app.track;
    // 标签组居中；收起在底部播放条末尾（定稿 v32），左上、右上都不放按钮
    return Positioned(
      left: 0,
      right: 0,
      top: 32,
      child: _ControlsVisibility(
        visible: visible,
        fadeDuration: _NowPlayingPageState.controlsFadeDuration,
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              CoverPill(
                label: context.l10n.npTitle,
                active: app.npTab == NpTab.lyrics && !t.mv,
                enabled: !t.mv,
                onTap: () => app.setNpTab(NpTab.lyrics),
              ),
              if (app.canComments) ...[
                const SizedBox(width: 8),
                CoverPill(
                  label: context.l10n.npComments,
                  active: app.npTab == NpTab.comments,
                  onTap: () => app.setNpTab(NpTab.comments),
                ),
              ],
              const SizedBox(width: 8),
              CoverPill(
                label: context.l10n.miniQueue,
                active:
                    t.mv ||
                    app.npTab == NpTab.queue ||
                    (app.npTab == NpTab.similar && !app.canSimilar) ||
                    (app.npTab == NpTab.comments && !app.canComments),
                onTap: () => app.setNpTab(NpTab.queue),
              ),
              if (app.canSimilar) ...[
                const SizedBox(width: 8),
                CoverPill(
                  label: context.l10n.npSimilar,
                  active: app.npTab == NpTab.similar && !t.mv,
                  onTap: () => app.setNpTab(NpTab.similar),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _LyricsShareButton extends StatelessWidget {
  const _LyricsShareButton();

  Future<void> _save(BuildContext context) async {
    final app = context.appRead;
    final l = context.l10n;
    final t = app.track;
    final lines = app.lyricLines;
    final idx = app.lyricIndex;
    final current = idx >= 0 && idx < lines.length
        ? lines[idx].text
        : (lines.isNotEmpty ? lines.first.text : '');
    final next = idx >= 0 && idx + 1 < lines.length
        ? lines[idx + 1].text
        : '';
    final pal = CoverColors.instance.peek(t.cover) ?? CoverPalette.fallback;
    final bytes = await renderLyricShareCard(
      currentLine: current,
      nextLine: next,
      title: t.title,
      artist: t.artist,
      album: t.album,
      seed: pal.deep,
    );
    if (bytes == null) {
      if (context.mounted) showToast(l.lyricsShareFailed);
      return;
    }
    try {
      final loc = await getSaveLocation(
        suggestedName: lyricShareFileName(t.ref?.id ?? t.key),
        acceptedTypeGroups: const [
          XTypeGroup(label: 'PNG', extensions: ['png']),
        ],
      );
      if (loc == null) return;
      await File(loc.path).writeAsBytes(bytes, flush: true);
      if (context.mounted) showToast(l.stateSaved);
    } catch (_) {
      if (context.mounted) showToast(l.lyricsShareFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return RoundBtn(
      key: const ValueKey('lyrics-share'),
      icon: 'link',
      tip: l.lyricsShare,
      onCover: true,
      size: 40,
      onTap: (ctx) => _save(ctx),
    );
  }
}

/// 「来自 …」：队列的来处。不知道来处时调用方不放这一行（顶部标签已经写了「正在播放」）。
/// 来处是专辑或歌单时，名字可以点进去。
class _FromLink extends StatelessWidget {
  const _FromLink({required this.size});
  final double size;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final name = app.queueName;
    final style = ts(size, w: w700, f: F.semi, c: wa(0.6));
    if (name.isEmpty) return const SizedBox.shrink();
    return _Link(
      name,
      prefix: context.l10n.npFromPrefix,
      route: app.queueFromRoute,
      style: style,
    );
  }
}

/// 正在播放页上能点的文字：悬停时白 100% + 下划线，点了收起正在播放、打开 [route]。
/// [route] 为空时就是普通文字。[prefix] 不参与点击。
class _Link extends StatelessWidget {
  const _Link(
    this.text, {
    required this.route,
    required this.style,
    this.prefix = '',
    this.lines = 1,
    this.contentRating,
    this.onCover = false,
  });
  final String text, prefix;
  final String? route;
  final TextStyle style;
  final int lines;
  final m.ContentRating? contentRating;
  final bool onCover;

  @override
  Widget build(BuildContext context) {
    final r = route;
    Widget line(bool h) {
      final t = Text.rich(
        TextSpan(
          children: [
            if (prefix.isNotEmpty) TextSpan(text: prefix),
            TextSpan(
              text: text,
              style: h
                  ? const TextStyle(
                      color: white,
                      decoration: TextDecoration.underline,
                      decorationColor: white,
                    )
                  : null,
            ),
          ],
        ),
        style: style,
        maxLines: lines,
        overflow: TextOverflow.ellipsis,
      );
      if (contentRating != m.ContentRating.explicit) return t;
      return Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Flexible(child: t),
          const SizedBox(width: 8),
          ExplicitBadge(contentRating, onCover: onCover),
        ],
      );
    }
    if (r == null) return line(false);
    return Tap(
      onTap: () => context.appRead.open(r),
      builder: (_, h, _) => line(h),
    );
  }
}

class _TrackInfo extends StatelessWidget {
  const _TrackInfo({required this.track});
  final Track track;

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    return Positioned(
      left: 0,
      right: 0,
      top: 108,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (app.queueName.isNotEmpty) ...[
            _FromLink(size: 13),
            const SizedBox(height: 4),
          ],
          _Link(
            track.title,
            route: app.albumRouteOf(track),
            style: ts(22, w: w900, f: F.wide, c: white),
            contentRating: track.ref?.contentRating,
            onCover: true,
          ),
          const SizedBox(height: 6),
          LinkText(
            [
              ...joinLinks([artistLinks(app, track)]),
            ],
            hover: white,
            style: ts(13, w: w600, c: wa(0.65)),
          ),
          if (app.lyricsSourceLabel.isNotEmpty ||
              app.plainLyrics.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                _SourceBadge(
                  label: app.hasLyrics
                      ? app.lyricsSourceLabel
                      : (app.lyricsSourceLabel.isEmpty
                            ? context.l10n.lyricsPlainText
                            : '${app.lyricsSourceLabel} (${context.l10n.lyricsPlainText})'),
                  onTap: () => _showLyricsControl(context),
                ),
                if (!app.hasLyrics && app.plainLyrics.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  _SourceBadge(
                    label: '↻ ${context.l10n.lyricsTryAnotherSource}',
                    onTap: () => app.retryLyricsNextSource(),
                  ),
                ],
              ],
            ),
          ],
          const SizedBox(height: 22),
          Container(
            width: 48,
            height: 3,
            decoration: squircle(2, color: wa(0.35)),
          ),
        ],
      ),
    );
  }
}

/// 没有歌词时的大字歌曲信息。
class _BigInfo extends StatelessWidget {
  const _BigInfo({super.key, required this.track});
  final Track track;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: const Alignment(-1, -0.02),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (context.app.queueName.isNotEmpty) ...[
            const FadeIn(child: _FromLink(size: 18)),
            const SizedBox(height: 6),
          ],
          FadeIn(
            delay: 60,
            child: _Link(
              track.title,
              route: context.app.albumRouteOf(track),
              style: ts(64, w: w900, f: F.wide, c: white, h: 1.05),
              lines: 2,
              contentRating: track.ref?.contentRating,
              onCover: true,
            ),
          ),
          const SizedBox(height: 14),
          FadeIn(
            delay: 120,
            child: LinkText(
              joinLinks([artistLinks(context.app, track)]),
              hover: white,
              style: ts(24, w: w700, f: F.semi, c: wa(0.75)),
            ),
          ),
        ],
      ),
    );
  }
}

/// 没有逐行时间戳时的纯文本歌词：居中、可读、可滚动。
class _PlainLyrics extends StatelessWidget {
  const _PlainLyrics({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final lines = text
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .toList();
    return Center(
      child: ScrollEdgeFade(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 60),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _SourceBadge(
                label: '${l.lyricsPlainText} · ${l.lyricsTryAnotherSource} ↻',
                onTap: () => _showLyricsControl(context),
              ),
              const SizedBox(height: 24),
              for (final line in lines)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(
                    line.trim(),
                    textAlign: TextAlign.center,
                    style: context.app.lyricFont == LyricFont.standard
                        ? ts(22, w: w600, f: F.body, c: white)
                        : ts(22, w: w900, f: F.wide, c: white),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 歌词来源小徽标：点一下打开歌词控制面板。
class _SourceBadge extends StatelessWidget {
  const _SourceBadge({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tap(
      onTap: onTap,
      builder: (_, h, _) => AnimatedContainer(
        duration: fast,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: squircle(
          999,
          color: h ? wa(0.22) : wa(0.14),
          side: BorderSide(color: wa(0.18)),
        ),
        child: Text(
          label,
          style: ts(13, w: w700, f: F.semi, c: white),
        ),
      ),
    );
  }
}

// ───────────── 歌词 ─────────────

/// Identity of a hard-reanchor for the smooth lyric clock. A change in any
/// field (track, seek, play/pause, per-track offset) drops interpolation and
/// restarts from the reported audio position on the next frame.
class LyricsClockAnchor {
  const LyricsClockAnchor({
    required this.trackKey,
    required this.seekRevision,
    required this.playing,
    required this.offsetMs,
  });

  final String trackKey;
  final int seekRevision;
  final bool playing;
  final int offsetMs;

  @override
  bool operator ==(Object other) =>
      other is LyricsClockAnchor &&
      other.trackKey == trackKey &&
      other.seekRevision == seekRevision &&
      other.playing == playing &&
      other.offsetMs == offsetMs;

  @override
  int get hashCode => Object.hash(trackKey, seekRevision, playing, offsetMs);
}

/// Smooth 60 Hz wall-clock interpolation of the audio position (milliseconds).
///
/// The engine reports position at ~10 Hz; this clock interpolates between
/// reports at the [FrameClock] rate so word-synced lyrics move smoothly. It
/// ignores small jitter (within [driftToleranceMs]) and never steps backward
/// across a line boundary for a small backward report (within
/// [backwardHysteresisMs]). A large jump, or any [LyricsClockAnchor] change,
/// hard-reanchors to the reported position.
class LyricsWallClock {
  LyricsWallClock({
    required this.audioMs,
    required this.anchor,
    required this.onSample,
    this.driftToleranceMs = 160,
    this.backwardHysteresisMs = 350,
    FrameClock? clock,
  }) : _clock = clock ?? FrameClock.instance;

  /// Latest audio position in milliseconds (read once per frame).
  final int Function() audioMs;

  /// Current anchor identity; a change forces a hard reanchor.
  final LyricsClockAnchor Function() anchor;

  /// Receives the interpolated position in milliseconds each frame.
  final ValueChanged<int> onSample;

  /// Reports farther than this (ms) from the interpolation cause a reanchor.
  final int driftToleranceMs;

  /// Backward reports within this (ms) of the last sample are ignored.
  final int backwardHysteresisMs;

  final FrameClock _clock;

  LyricsClockAnchor? _id;
  int _anchorAudioMs = 0;
  int _anchorWallMs = 0;
  int _prevLive = 0;
  bool _hasPrev = false;
  bool _active = false;

  /// Whether the clock is currently subscribed to the [FrameClock].
  bool get active => _active;

  /// Whether a sample has been produced (anchored).
  bool get anchored => _hasPrev;

  /// Subscribes or unsubscribes the frame tick. (Re)subscribing forces the
  /// next frame to hard-reanchor.
  void setActive(bool value) {
    if (value == _active) return;
    _active = value;
    _hasPrev = false;
    if (value) {
      _clock.add(_tick);
    } else {
      _clock.remove(_tick);
    }
  }

  void _tick(Duration now, double _) => sample(now.inMilliseconds);

  /// Interpolates the position at [wallMs] from the current [audioMs] report.
  /// Public so tests can drive it without a real clock.
  int sample(int wallMs) {
    final audio = audioMs();
    final id = anchor();
    if (!_hasPrev || id != _id) {
      _id = id;
      _anchorAudioMs = audio;
      _anchorWallMs = wallMs;
      _prevLive = audio;
      _hasPrev = true;
      onSample(audio);
      return audio;
    }
    // Paused: never extrapolate forward. Hold steady at the reported audio
    // position so a paused exit fade / seek / offset change can never advance
    // the sweep time. Re-reporting the anchor each frame keeps the next resume
    // (an anchor change) hard-reanchoring from the held position.
    if (!id.playing) {
      _anchorAudioMs = audio;
      _anchorWallMs = wallMs;
      _prevLive = audio;
      onSample(audio);
      return audio;
    }
    final live = _anchorAudioMs + (wallMs - _anchorWallMs);
    // Backward report: ignore a small step back across a line boundary.
    if (audio < _prevLive && _prevLive - audio <= backwardHysteresisMs) {
      final out = live < _prevLive ? _prevLive : live;
      _prevLive = out;
      onSample(out);
      return out;
    }
    // Drift beyond tolerance (either direction): reanchor to the report.
    if ((audio - live).abs() > driftToleranceMs) {
      _anchorAudioMs = audio;
      _anchorWallMs = wallMs;
      _prevLive = audio;
      onSample(audio);
      return audio;
    }
    // Within tolerance: keep interpolating, ignore the jitter.
    _prevLive = live;
    onSample(live);
    return live;
  }

  /// Drops the anchor; the next sample hard-reanchors.
  void reset() {
    _hasPrev = false;
    _id = null;
  }
}

/// Effective lyric millisecond position: the audio position minus the
/// per-track lyrics offset. The word cue timestamps live in this space, so the
/// sweep clock and `lyricAnchorIndex` must both use it.
@visibleForTesting
int lyricEffectiveMs({required int positionMs, required int offsetMs}) =>
    positionMs - offsetMs;

/// 当前行最大，上下渐淡；换行时整列平滑上移，字号也跟着变。
class _Lyrics extends StatefulWidget {
  const _Lyrics();

  @override
  State<_Lyrics> createState() => _LyricsState();
}

class _LyricsState extends State<_Lyrics> with SingleTickerProviderStateMixin {
  /// 用户用滚轮 / 触控板滚动时进入「浏览」：所有行都是小字，排版和当前行
  /// 无关，位置 [_abs] 只听手势；正在唱的行照常往下走，只靠高亮区分。
  /// 停手 3 秒后回到跟随，当前行重新放大。
  bool _scrolling = false;
  LyricsGeometry? _prevGeometry;
  double _abs = 0;
  Timer? _back;

  /// 进入浏览的时间：前 520ms 当前行在缩小，行的位置用同样的时长跟上，免得叠在一起。
  DateTime _since = DateTime(0);
  bool get _settling =>
      DateTime.now().difference(_since) < const Duration(milliseconds: 520);

  /// 上一下是鼠标滚轮：一格跳得远，位置用 90ms 补间；触控板和惯性直接跟手。
  bool _wheel = false;

  // 触控板松手后的惯性：按松手前的速度用摩擦减速。
  late final Ticker _fling = createTicker(_onFling);
  FrictionSimulation? _sim;
  double _vel = 0; // px/s，最近几次移动平滑出来的
  DateTime _lastMove = DateTime(0);
  double _min = 0, _max = 0;

  // mpv 以约 10 Hz 更新播放进度，而歌词树只在当前行（或歌词列表）变化时才需要重建。
  AppState? _posApp;
  int? _posPlaying;
  List<LyricLine>? _posLines;

  // 逐字歌词用的 60 Hz 平滑墙钟位置（毫秒）。逐行 / 空闲歌词仍走原来的
  // Text fontSize==40 路径，从不订阅时钟。
  final ValueNotifier<int> _liveMs = ValueNotifier(0);

  /// 当前唱/刚唱完那行的「活跃强度」：1 = 全亮，0 = 已淡出。逐字行的
  /// 抬升 / 缩放 / 辉光都乘这个值；退场时在 500ms 内从 1 平滑降到 0。
  final ValueNotifier<double> _activeGlow = ValueNotifier(1);
  late final LyricsWallClock _wall = LyricsWallClock(
    // Effective lyric time: the word cue timestamps live in
    // (position - offset) space, so the sweep must be fed the same value
    // `lyricAnchorIndex` uses. The offset is also part of the anchor identity,
    // so an offset change hard-reanchors on the next frame.
    audioMs: () => lyricEffectiveMs(
      positionMs: ((_posApp?.position ?? 0) * 1000).round(),
      offsetMs: _posApp?.currentLyricsOffset ?? 0,
    ),
    anchor: _anchorNow,
    onSample: (v) {
      if (_liveMs.value != v) _liveMs.value = v;
      _tickExit();
    },
  );
  bool _clockActive = false;

  /// Last anchor identity seen by [_syncClock]; a change forces an immediate
  /// [_syncLiveMs] so paused seeks / offset edits land on the current frame.
  LyricsClockAnchor? _lastAnchor;

  /// Pushes the effective lyric position into [_liveMs] right now. Used while
  /// paused (the clock is unsubscribed) and after any anchor change so a paused
  /// `seekLyric` / offset edit repaints the sweep on the current frame.
  void _syncLiveMs() {
    final app = _posApp;
    if (app == null || !mounted) return;
    final v = lyricEffectiveMs(
      positionMs: (app.position * 1000).round(),
      offsetMs: app.currentLyricsOffset,
    );
    if (_liveMs.value != v) _liveMs.value = v;
  }

  LyricsClockAnchor _anchorNow() {
    final app = _posApp;
    return LyricsClockAnchor(
      trackKey: app?.track.key ?? '',
      seekRevision: app?.seekRevision ?? 0,
      playing: app?.playing ?? false,
      offsetMs: app?.currentLyricsOffset ?? 0,
    );
  }

  /// 没有可用逐行时间（空歌词，或所有 cue 同一毫秒）的歌词不参与插值。
  bool get _untimed {
    final ls = _posApp?.lyricLines ?? const [];
    if (ls.isEmpty) return true;
    if (ls.length >= 2 && ls.every((l) => l.start == ls.first.start)) {
      return true;
    }
    return false;
  }

  // ── 退场淡出（Commit 3）──
  // 一行唱完（clearAt 间奏，或下一行开始）时，不硬切活跃强度，而是让
  // [_activeGlow] 在 ~500ms 内平滑降到 0；200ms 内同一行又被唱到（回退）
  // 则直接复位，避免闪烁。
  bool _exitActive = false;
  int _exitRow = -1;
  int _exitStartWall = 0;
  static const _rewindHysteresisMs = 200;

  /// 当前正在唱的那行是否带逐字时间（逐字行的扫光需要时钟）。
  bool get _activeHasWords {
    final i = _posPlaying;
    if (i == null || i < 0) return false;
    final ls = _posLines;
    if (ls == null || i >= ls.length) return false;
    return ls[i].words.isNotEmpty;
  }

  /// Whether a prelude/interlude breathing-dot countdown is in its window
  /// at the current effective position (see `lm.lyricInterludeState`).
  bool get _interludeCountdownActive {
    final app = _posApp;
    if (app == null) return false;
    final ls = app.lyricLines;
    if (ls.isEmpty) return false;
    return lm
        .lyricInterludeState(
          positionMs: lyricEffectiveMs(
            positionMs: (app.position * 1000).round(),
            offsetMs: app.currentLyricsOffset,
          ),
          lyricIndex: app.lyricIndex,
          anchorRow: app.lyricAnchorIndex,
          starts: [for (final l in ls) l.start],
          clearAts: [for (final l in ls) l.clearAt],
        )
        .active;
  }

  bool get _wantClock {
    final app = _posApp;
    if (app == null || !mounted || _scrolling) return false;
    if (_untimed) return false;
    // 退场淡出期间即使暂停也要跑时钟，让辉光平滑熄灭。
    if (_exitActive) return true;
    if (!app.playing) return false;
    // Breathing-dot countdowns tick the clock too (paused/scrolling above
    // already returned false, so this never runs while paused).
    if (_interludeCountdownActive) return true;
    return app.lyricsWordSynced || _activeHasWords;
  }

  void _syncClock() {
    // Any anchor change (track / seek / play-pause / offset) must reflect on
    // the current frame even when the clock is not subscribed (paused).
    final anchor = _anchorNow();
    if (anchor != _lastAnchor) {
      _lastAnchor = anchor;
      _syncLiveMs();
    }
    final want = _wantClock;
    if (want == _clockActive) return;
    _clockActive = want;
    _wall.setActive(want);
  }

  /// 每帧推进退场淡出：把 [_activeGlow] 从 1 平滑降到 0，降完就收掉退场态。
  /// 用单调墙钟（不是歌曲进度）计时，所以在任意歌曲时间戳（0s 或 180s）
  /// 退场都能在 500ms 内平滑熄灭。
  void _tickExit() {
    if (!_exitActive) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_exitStartWall < 0) _exitStartWall = now;
    final intensity = lm.lyricExitIntensity(now - _exitStartWall);
    if (_activeGlow.value != intensity) _activeGlow.value = intensity;
    if (intensity <= 0) {
      _exitActive = false;
      _exitRow = -1;
      _syncClock();
    }
  }

  /// 行切换时维护退场态。prev 是上一条正在唱的行；playing 是现在正在唱的
  /// 行（-1 表示进入间奏 / 结束）。
  void _handleExit(int? prev, int playing) {
    if (prev == null || prev < 0 || playing == prev) return;
    // 200ms 内又唱回刚退场的那行：复位，不闪。用单调墙钟比较，绝不用
    // 歌曲进度（_liveMs），否则在 180s 处回退会永远超过 200ms。
    if (_exitActive &&
        _exitRow == playing &&
        lyricExitShouldRewind(
          exitStartWall: _exitStartWall,
          nowWall: DateTime.now().millisecondsSinceEpoch,
          hysteresisMs: _rewindHysteresisMs,
        )) {
      _exitActive = false;
      _exitRow = -1;
      _activeGlow.value = 1;
      return;
    }
    if (!_exitActive) {
      _exitRow = prev;
      _exitStartWall = DateTime.now().millisecondsSinceEpoch;
      _exitActive = true;
      _activeGlow.value = 1;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final app = context.app;
    if (identical(app, _posApp)) return;
    _posApp?.pos.removeListener(_onPosition);
    _posApp = app;
    app.pos.addListener(_onPosition);
  }

  void _onPosition() {
    final app = _posApp;
    if (app == null || !mounted) return;
    // Paused (or clock not subscribed): the sweep is not ticking, so push the
    // new position through immediately for a same-line paused seek.
    if (!app.playing || !_clockActive) _syncLiveMs();
    // Re-evaluate the clock subscription on every position report so a
    // countdown window entered mid-gap subscribes without waiting for the
    // next line change; paused reports unsubscribe again.
    _syncClock();
    final playing = app.lyricIndex;
    final lines = app.lyricLines;
    if (playing == _posPlaying && identical(lines, _posLines)) return;
    final prev = _posPlaying;
    _posPlaying = playing;
    _posLines = lines;
    _handleExit(prev, playing);
    setState(() {});
  }

  @override
  void dispose() {
    _posApp?.pos.removeListener(_onPosition);
    _wall.setActive(false);
    _liveMs.dispose();
    _activeGlow.dispose();
    _back?.cancel();
    _fling.dispose();
    super.dispose();
  }

  void _onFling(Duration t) {
    final sim = _sim;
    if (sim == null || !mounted) return;
    final s = t.inMicroseconds / 1e6;
    final x = sim.x(s).clamp(_min, _max).toDouble();
    final done = sim.isDone(s) || x == _min || x == _max;
    setState(() => _abs = x);
    _back?.cancel();
    _back = Timer(const Duration(seconds: 3), _resume);
    if (done) _stopFling();
  }

  void _stopFling() {
    _sim = null;
    if (_fling.isActive) _fling.stop();
  }

  /// 触控板一次移动：记下速度，松手时用。
  void _pan(double dy, void Function(double) scroll) {
    _stopFling();
    final now = DateTime.now();
    final dt = now.difference(_lastMove).inMicroseconds / 1e6;
    _lastMove = now;
    final v = dt > 0 && dt < 0.1 ? dy / dt : 0.0;
    _vel = _vel * 0.4 + v * 0.6;
    _wheel = false;
    scroll(dy);
  }

  void _panEnd() {
    // 停住一会儿再松手不算甩
    final idle = DateTime.now().difference(_lastMove).inMilliseconds > 80;
    if (!_scrolling || idle || _vel.abs() < 80) return;
    // 减速快一点；慢到 20px/s 就停，免得尾巴拖很久
    _sim = FrictionSimulation(
      0.03,
      _abs,
      _vel,
      tolerance: const Tolerance(velocity: 20, distance: 0.5),
    );
    _vel = 0;
    _fling.start();
  }

  void _scrollBy(double dy, double from, double min, double max) {
    _back?.cancel();
    _min = min;
    _max = max;
    setState(() {
      if (!_scrolling) {
        _abs = from;
        _since = DateTime.now();
      }
      _scrolling = true;
      _abs = (_abs + dy).clamp(min, max).toDouble();
    });
    _back = Timer(const Duration(seconds: 3), _resume);
  }

  void _resume() {
    _back?.cancel();
    _stopFling();
    if (mounted) setState(() => _scrolling = false);
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    _syncClock();
    final mode = app.lyricMode;
    final ls = app.lyricLines;
    if (ls.isEmpty) return const SizedBox.shrink();
    final playing = app.lyricIndex;
    _posPlaying = playing;
    _posLines = ls;
    // Duet spatial staging only opts in when this track actually has a
    // right-side vocalist line; solo tracks keep the plain left layout.
    final hasDuetRight = ls.any(
      (l) =>
          lm.vocalRoleForAgentText(l.agent, l.text) == lm.VocalRole.duetRight,
    );
    return LayoutBuilder(
      builder: (context, box) {
        const maxW = 760.0;
        final reduceMotion = MediaQuery.disableAnimationsOf(context);
        final baseScaler = MediaQuery.textScalerOf(context);
        final lyricScaler = app.lyricTextScale == 1.0
            ? baseScaler
            : TextScaler.linear(
                baseScaler.scale(1.0) * app.lyricTextScale,
              );
        final spec = LyricsGeometrySpec(
          lines: ls,
          mode: mode,
          maxWidth: maxW,
          textScaler: lyricScaler,
          locale: Localizations.maybeLocaleOf(context),
          showRomanization: app.showRomanization,
          lyricFont: app.lyricFont,
        );
        final geometry = lyricsGeometryFor(spec);
        final activeRow = _scrolling ? -1 : playing;
        final lastLine = playing >= 0 ? playing : app.lyricAnchorIndex;
        final anchorRow = math.max(0, lastLine);
        // 当前行放在区域约 30% 的高度上
        final anchor = box.maxHeight * 0.30;
        final follow = geometry.top(anchorRow, activeRow: playing) - anchor;
        // 往上最多滚到第一行露在顶部渐变下面，往下最多滚到最后一行停在锚点
        final minOff = -(box.maxHeight * 0.08 + 24);
        final maxOff = math.max(
          minOff,
          geometry.top(geometry.lineCount - 1, activeRow: -1) - anchor,
        );
        final prevGeometry = _prevGeometry;
        if (_scrolling &&
            prevGeometry != null &&
            identical(spec.lines, prevGeometry.spec.lines) &&
            prevGeometry.spec != spec) {
          _abs = relayoutBrowseOffset(
            prev: prevGeometry,
            next: geometry,
            prevOffset: _abs,
            viewportHeight: box.maxHeight,
          ).clamp(minOff, maxOff).toDouble();
        }
        _prevGeometry = geometry;
        final offset = _scrolling ? _abs : follow;
        // 开始滚动时当前行缩小，但位置不动，下面的行往上收
        void scroll(double dy) => _scrollBy(
          dy,
          geometry.top(anchorRow, activeRow: -1) - anchor,
          minOff,
          maxOff,
        );

        // Build only the rows that can be painted. The extra margin keeps springing rows alive
        // until active-line size changes can no longer carry them into the visible viewport.
        final overscan = math.max(
          280.0,
          geometry.maxActiveDelta + geometry.maxBrowseHeight + spec.gap + 80,
        );
        final window = geometry.visibleWindow(
          activeRow: activeRow,
          offset: offset,
          viewportHeight: box.maxHeight,
          overscan: overscan,
        );

        // Breathing dots for a prelude/interlude gap. Presence is gated on
        // the gap shape (so entering the countdown window needs no rebuild);
        // the _liveMs builder decides visibility/progress per tick. The dots
        // are a separate Stack child: rows, tops and line count untouched.
        final starts = [for (final l in ls) l.start];
        final clearAts = [for (final l in ls) l.clearAt];
        final dotAnchor = app.lyricAnchorIndex;
        final hasInterludeGap =
            playing == -1 &&
            ls.isNotEmpty &&
            (dotAnchor < 0
                ? ls.first.start >= 3500
                : dotAnchor + 1 < ls.length &&
                      ls[dotAnchor].clearAt != null &&
                      ls[dotAnchor + 1].start - ls[dotAnchor].clearAt! >= 4000);
        final double? dotsTop = !hasInterludeGap
            ? null
            : dotAnchor < 0
            ? geometry.top(0, activeRow: activeRow) - offset - 30
            : geometry.top(dotAnchor, activeRow: activeRow) -
                  offset +
                  geometry.height(dotAnchor, activeRow: activeRow) +
                  (spec.gap - 10) / 2;

        return Listener(
          onPointerSignal: (e) {
            // 鼠标滚轮一格的距离太小，放大一些；触控板走下面的 panZoom，跟手不放大
            if (e is PointerScrollEvent) {
              _stopFling();
              _wheel = true;
              scroll(e.scrollDelta.dy * 2.5);
            }
          },
          // 触控板：手指移动距离放大 2 倍，松手后有惯性
          onPointerPanZoomUpdate: (e) => _pan(-e.panDelta.dy * 2, scroll),
          onPointerPanZoomEnd: (_) => _panEnd(),
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (r) => LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [ba(0), black, black, ba(0)],
              stops: const [0, 0.08, 0.86, 1],
            ).createShader(r),
            child: ClipRect(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  // 整块接住滚动，行与行之间的空隙也能滚
                  const Positioned.fill(
                    child: ColoredBox(color: Color(0x00000000)),
                  ),
                  for (var i = window.start; i < window.end; i++)
                    AnimatedPositioned(
                      key: ValueKey(i),
                      // 手动滚动时跟手，自动跟随时用弹簧
                      duration: Duration(
                        milliseconds: !_scrolling
                            ? 700
                            : (_settling ? 520 : (_wheel ? 90 : 0)),
                      ),
                      curve: !_scrolling
                          ? const SpringCurve(bounce: 0.08)
                          : (_settling ? Curves.easeOutCubic : Curves.linear),
                      left: 0,
                      width: maxW,
                      top: geometry.top(i, activeRow: activeRow) - offset,
                      child: _LyricRow(
                        main: geometry.mainText(i),
                        sub: geometry.subText(i),
                        distance: playing >= 0
                            ? (i - playing).abs()
                            : (i - anchorRow).abs() + 1,
                        current: i == playing && !_scrolling,
                        browsing: _scrolling,
                        size: spec.big,
                        subSize: spec.subBig,
                        small: spec.small,
                        subSmall: spec.subSmall,
                        mainHeight: geometry.mainHeight(i),
                        roman: geometry.romanText(i),
                        romanHeight: geometry.romanHeight(i),
                        subGap: spec.subGap,
                        // 逐字扫光给「正在唱」以及刚唱完正在 500ms 退场的那一行
                        // （非浏览、显示原文、带逐字时间）；其余行保持 Text 路径。
                        // 退场行保留 _WordSweep，让 _activeGlow 把辉光/抬升平滑熄灭。
                        font: spec.lyricFont,
                        words:
                            lyricRowUsesSweep(
                              active: i == playing,
                              exiting: _exitActive && _exitRow == i,
                              scrolling: _scrolling,
                              mode: mode,
                              hasWords: ls[i].words.isNotEmpty,
                            )
                            ? ls[i].words
                            : const <m.LyricWord>[],
                        liveMs: _liveMs,
                        intensity: (_exitActive && _exitRow == i)
                            ? _activeGlow
                            : null,
                        exiting: _exitActive && _exitRow == i,
                        reduceMotion: reduceMotion,
                        textScaler: spec.textScaler,
                        locale: spec.locale,
                        align: lyricRowAlign(
                          agent: ls[i].agent,
                          text: ls[i].text,
                          mainRtl: lm.isRtlText(geometry.mainText(i)),
                          hasDuetRight: hasDuetRight,
                        ),
                        onTap: () {
                          _resume();
                          app.seekLyric(i);
                        },
                      ),
                    ),
                  if (dotsTop != null)
                    Positioned(
                      left: 0,
                      right: 0,
                      top: dotsTop,
                      child: RepaintBoundary(
                        child: ValueListenableBuilder<int>(
                          valueListenable: _liveMs,
                          builder: (_, ms, _) {
                            final s = lm.lyricInterludeState(
                              positionMs: ms,
                              lyricIndex: playing,
                              anchorRow: dotAnchor,
                              starts: starts,
                              clearAts: clearAts,
                            );
                            if (!s.active) return const SizedBox.shrink();
                            return Center(
                              child: _InterludeDots(
                                key: const ValueKey('interlude-dots'),
                                dotOpacities: s.dotOpacities,
                                fade: s.fade,
                              ),
                            );
                          },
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

/// Breathing countdown dots for a prelude/interlude gap (see
/// `lm.lyricInterludeState`). Painted in the anchor gap only; never a lyric
/// row, so it cannot shift row positions or change the line count.
class _InterludeDots extends StatelessWidget {
  const _InterludeDots({
    super.key,
    required this.dotOpacities,
    required this.fade,
  });

  final List<double> dotOpacities;
  final double fade;

  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: fade,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final o in dotOpacities)
            Container(
              width: 7,
              height: 7,
              margin: const EdgeInsets.symmetric(horizontal: 3),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: white.withValues(alpha: o),
              ),
            ),
        ],
      ),
    );
  }
}

class _LyricRow extends StatelessWidget {
  const _LyricRow({
    required this.main,
    required this.sub,
    required this.distance,
    required this.current,
    required this.browsing,
    required this.size,
    required this.subSize,
    required this.small,
    required this.subSmall,
    required this.mainHeight,
    required this.font,
    required this.roman,
    required this.romanHeight,
    required this.subGap,
    required this.words,
    required this.liveMs,
    required this.intensity,
    required this.exiting,
    required this.reduceMotion,
    required this.textScaler,
    required this.locale,
    required this.align,
    required this.onTap,
  });

  final String main;
  final String? sub;
  final int distance;

  /// [current]：放大的当前行。[browsing]：用户在滚动，正在唱的行（distance 0）
  /// 全亮，其他行统一半透明，滚到远处也看得清。
  final bool current, browsing;

  /// 当前行的字号；其他行同样排版，歌词缩到 [small] 倍、翻译缩到 [subSmall] 倍。
  final double size, subSize, small, subSmall;

  /// 歌词按 [size] 排版时的高度，用来把翻译放在缩小后的歌词正下方。
  final double mainHeight;

  /// Inline romanization below the main line (above translation when both
  /// are present), stacked using [romanHeight] and [subGap] at the current scale.
  final String? roman;
  final double romanHeight, subGap;
  final LyricFont font;

  /// 非空表示这一行要显示逐字扫光（仅当前行、非浏览、显示原文时）。
  final List<m.LyricWord> words;
  final ValueListenable<int> liveMs;

  /// 退场行的活跃强度（1→0）；null 表示满强度。
  final ValueListenable<double>? intensity;

  /// 这一行刚唱完、正在 500ms 淡出（只影响 AnimatedOpacity 时长）。
  final bool exiting;

  final bool reduceMotion;
  final TextScaler textScaler;
  final Locale? locale;

  /// Spatial alignment of this row (duet staging); RTL text overrides to
  /// right in [build].
  final TextAlign align;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final base = browsing
        ? (distance == 0 ? 1.0 : 0.45)
        : switch (distance) {
            0 => 1.0,
            1 => 0.5,
            2 => 0.3,
            _ => 0.18,
          };
    final rtl = lm.isRtlText(main);
    final effectiveAlign = rtl ? TextAlign.right : align;
    final scaleAlignment = switch (effectiveAlign) {
      TextAlign.center => Alignment.topCenter,
      TextAlign.right => Alignment.topRight,
      _ => Alignment.topLeft,
    };
    final joined = lm.isJoinedScript(main);
    final letterSpacing = joined ? 0.0 : null;
    final style = ts(
      size,
      w: font == LyricFont.standard ? w600 : w900,
      f: font == LyricFont.standard ? F.body : F.wide,
      c: white,
      h: 1.1,
      ls: letterSpacing,
    );
    return Tap(
      onTap: onTap,
      builder: (_, h, _) => AnimatedOpacity(
        // 退场行用 500ms 淡出，其余（含 hover）保持 260ms。
        duration: Duration(milliseconds: exiting ? 500 : 260),
        opacity: h && distance != 0 ? math.max(base, 0.75) : base,
        child: TweenAnimationBuilder<double>(
          // 0 = 其他行，1 = 当前行
          tween: Tween(end: current ? 1 : 0),
          duration: const Duration(milliseconds: 520),
          curve: Curves.easeOutCubic,
          builder: (_, k, _) {
            // 只缩放绘制，不改排版：断行永远和当前行一样
            final km = small + (1 - small) * k;
            final ks = subSmall + (1 - subSmall) * k;
            final Widget lyric = Transform.scale(
              scale: km,
              alignment: scaleAlignment,
              child: words.isNotEmpty
                  ? _WordSweep(
                      font: font,
                      text: main,
                      words: words,
                      liveMs: liveMs,
                      intensity: intensity,
                      size: size,
                      maxWidth: 760,
                      mainHeight: mainHeight,
                      letterSpacing: letterSpacing,
                      rtl: rtl,
                      align: effectiveAlign,
                      reduceMotion: reduceMotion,
                      textScaler: textScaler,
                      locale: locale,
                    )
                  : Text(
                      main,
                      textDirection: rtl
                          ? TextDirection.rtl
                          : TextDirection.ltr,
                      textAlign: effectiveAlign,
                      style: style,
                    ),
            );
            final s = sub;
            final r = roman;
            if (s == null && r == null) return lyric;
            final double? romanTop = r == null
                ? null
                : mainHeight * km + subGap;
            final double subTop = r == null
                ? mainHeight * km + subGap
                : romanTop! + romanHeight * ks + subGap;
            return Stack(
              clipBehavior: Clip.none,
              children: [
                lyric,
                if (r != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: romanTop,
                    child: Transform.scale(
                      scale: ks,
                      alignment: scaleAlignment,
                      child: Text(
                        r,
                        textDirection: rtl
                            ? TextDirection.rtl
                            : TextDirection.ltr,
                        textAlign: effectiveAlign,
                        style: ts(subSize * 0.85, w: w600, c: wa(0.7), h: 1.25),
                      ),
                    ),
                  ),
                if (s != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: subTop,
                    child: Transform.scale(
                      scale: ks,
                      alignment: scaleAlignment,
                      child: Text(
                        s,
                        textDirection: rtl
                            ? TextDirection.rtl
                            : TextDirection.ltr,
                        textAlign: effectiveAlign,
                        style: ts(subSize, w: w700, c: wa(0.85), h: 1.3),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// CJK fallback stack, kept in sync with `theme.dart`'s `_fallback` (private
/// there) so the pre-laid-out karaoke paragraph measures like the `Text` path.
const _lyricFontFallback = <String>[
  'PingFang SC',
  'PingFang TC',
  'Hiragino Sans GB',
  'Hiragino Sans',
  'Apple SD Gothic Neo',
  'Heiti SC',
  'Microsoft YaHei',
  'Noto Sans CJK SC',
];

/// One word's character span inside [text] plus its sung time window.
@visibleForTesting
class LyricCharRange {
  const LyricCharRange(this.charStart, this.charEnd, this.startMs, this.endMs);
  final int charStart, charEnd, startMs, endMs;
}

/// Pre-laid-out karaoke wipe for the active word-synced line.
///
/// The line is laid out once into two `ui.Paragraph`s (a dim base and a bright
/// overlay). Each interpolated millisecond tick only recomputes the wipe edge
/// from the word boxes (`getBoxesForRange`) and repaints a clipped overlay —
/// no per-word `ShaderMask`/`saveLayer`. The whole thing sits inside a
/// [RepaintBoundary] so 60 Hz ticks never repaint sibling rows.
class _WordSweep extends StatefulWidget {
  const _WordSweep({
    required this.font,
    required this.text,
    required this.words,
    required this.liveMs,
    required this.intensity,
    required this.size,
    required this.maxWidth,
    required this.mainHeight,
    required this.letterSpacing,
    required this.rtl,
    required this.align,
    required this.reduceMotion,
    required this.textScaler,
    required this.locale,
  });

  final LyricFont font;
  final String text;
  final List<m.LyricWord> words;
  final ValueListenable<int> liveMs;
  final ValueListenable<double>? intensity;
  final double size, maxWidth, mainHeight;
  final double? letterSpacing;
  final bool rtl, reduceMotion;

  /// Spatial alignment of the swept paragraph. [rtl] still forces right
  /// alignment and the RTL text direction; LTR text keeps sweeping
  /// left-to-right even when right-aligned or centered.
  final TextAlign align;
  final TextScaler textScaler;
  final Locale? locale;

  @override
  State<_WordSweep> createState() => _WordSweepState();
}

class _WordSweepState extends State<_WordSweep> {
  ui.Paragraph? _lit;
  ui.Paragraph? _dim;
  List<LyricCharRange> _ranges = const [];
  double _paraHeight = 0;

  @override
  void initState() {
    super.initState();
    _layout();
  }

  @override
  void didUpdateWidget(_WordSweep old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text ||
        old.size != widget.size ||
        old.maxWidth != widget.maxWidth ||
        old.letterSpacing != widget.letterSpacing ||
        old.rtl != widget.rtl ||
        old.align != widget.align ||
        old.textScaler != widget.textScaler ||
        old.locale != widget.locale ||
        old.font != widget.font ||
        !listEquals(old.words, widget.words)) {
      _layout();
    }
  }

  void _layout() {
    final scale = widget.textScaler;
    ui.TextStyle textStyle(Color color) => ui.TextStyle(
      fontFamily: widget.font == LyricFont.standard ? 'Archivo' : 'ArchivoWide',
      fontFamilyFallback: _lyricFontFallback,
      fontSize: scale.scale(widget.size),
      fontWeight: widget.font == LyricFont.standard
          ? FontWeight.w600
          : FontWeight.w900,
      letterSpacing: widget.letterSpacing ?? 0,
      height: 1.1,
      color: color,
      locale: widget.locale,
    );
    ui.ParagraphStyle paragraphStyle() => ui.ParagraphStyle(
      textDirection: widget.rtl ? TextDirection.rtl : TextDirection.ltr,
      textAlign: widget.rtl ? TextAlign.right : widget.align,
      height: 1.1,
    );
    ui.Paragraph build(Color color) {
      final pb = ui.ParagraphBuilder(paragraphStyle())
        ..pushStyle(textStyle(color))
        ..addText(widget.text);
      return pb.build()
        ..layout(ui.ParagraphConstraints(width: widget.maxWidth));
    }

    final lit = build(white);
    final dim = build(white.withValues(alpha: 0.55));
    _ranges = _charRanges(widget.text, widget.words);
    _paraHeight = lit.height;
    _lit?.dispose();
    _dim?.dispose();
    _lit = lit;
    _dim = dim;
  }

  @override
  void dispose() {
    _lit?.dispose();
    _dim?.dispose();
    super.dispose();
  }

  Widget _content(int ms, double glow) {
    Widget painted = CustomPaint(
      size: Size(
        widget.maxWidth,
        _paraHeight > 0 ? _paraHeight : widget.mainHeight,
      ),
      painter: _SweepPainter(
        lit: _lit!,
        dim: _dim!,
        ranges: _ranges,
        textLength: widget.text.length,
        ms: ms,
        width: widget.maxWidth,
        rtl: widget.rtl,
        glow: glow,
        reduceMotion: widget.reduceMotion,
      ),
    );
    if (!widget.reduceMotion && glow > 0.001) {
      painted = Transform.translate(
        offset: Offset(0, -2.0 * glow),
        child: Transform.scale(
          scale: 1 + 0.02 * glow,
          alignment: widget.rtl
              ? Alignment.topRight
              : switch (widget.align) {
                  TextAlign.center => Alignment.topCenter,
                  TextAlign.right => Alignment.topRight,
                  _ => Alignment.topLeft,
                },
          child: painted,
        ),
      );
    }
    return painted;
  }

  @override
  Widget build(BuildContext context) {
    final intensity = widget.intensity;
    final Widget child = intensity == null
        ? ValueListenableBuilder<int>(
            valueListenable: widget.liveMs,
            builder: (_, ms, _) => _content(ms, 1),
          )
        : ValueListenableBuilder<double>(
            valueListenable: intensity,
            builder: (_, glow, _) => ValueListenableBuilder<int>(
              valueListenable: widget.liveMs,
              builder: (_, ms, _) => _content(ms, glow),
            ),
          );
    return RepaintBoundary(child: child);
  }
}

/// Maps each word's text to a character span in [text] (sequential `indexOf`,
/// falling back to the running cursor) so the wipe edge tracks real glyphs.
List<LyricCharRange> _charRanges(String text, List<m.LyricWord> words) {
  final out = <LyricCharRange>[];
  var cursor = 0;
  for (final w in words) {
    final wt = w.text.trim();
    if (wt.isEmpty) {
      out.add(LyricCharRange(cursor, cursor, w.start, w.end));
      continue;
    }
    final idx = text.indexOf(wt, cursor);
    final cs = idx >= 0 ? idx : cursor;
    final ce = math.min(text.length, cs + wt.length);
    out.add(LyricCharRange(cs, ce, w.start, w.end));
    cursor = ce;
  }
  return out;
}

/// The visual-line geometry of the karaoke wipe at one millisecond.
///
/// [litRects] are the paragraph-space rectangles to paint with the bright
/// paragraph: one full-width rect per visual line that is completely sung
/// (above the active line) plus the active line's rect clipped to the sung
/// edge. Lines below the active line are never included, so a wrapped line is
/// only lit up to its own sung prefix — never to the width of the line above.
@visibleForTesting
class LyricSweepLayout {
  const LyricSweepLayout({
    required this.sungEnd,
    required this.litRects,
    required this.activeTop,
    required this.activeBottom,
    required this.edgeX,
    required this.hasActive,
  });

  /// Character cursor (0..textLength) reached at this millisecond.
  final int sungEnd;

  /// Bright-paragraph clip rectangles in paragraph coordinates.
  final List<ui.Rect> litRects;

  /// Vertical band of the visual line currently being sung.
  final double activeTop;
  final double activeBottom;

  /// Horizontal sung edge on the active line (left edge in RTL).
  final double edgeX;

  /// Whether any character has been reached (an active line exists).
  final bool hasActive;
}

/// Pure geometry behind [_SweepPainter]; exposed so tests can assert per-line
/// clipping without a real canvas.
@visibleForTesting
LyricSweepLayout computeLyricSweepLayout({
  required ui.Paragraph paragraph,
  required List<LyricCharRange> ranges,
  required int textLength,
  required int ms,
  required double width,
  required bool rtl,
}) {
  var charPos = 0;
  var started = false;
  for (final r in ranges) {
    if (ms < r.startMs) break;
    started = true;
    final endMs = r.endMs > r.startMs ? r.endMs : r.startMs + 800;
    if (ms >= endMs) {
      charPos = r.charEnd;
    } else {
      final t = lm.lyricWordSweep(
        positionMs: ms,
        wordStartMs: r.startMs,
        wordEndMs: endMs,
      );
      charPos = (r.charStart + (r.charEnd - r.charStart) * t).round();
      break;
    }
  }
  final end = started ? charPos.clamp(0, textLength) : 0;
  final boxes = end > 0
      ? paragraph.getBoxesForRange(0, end)
      : const <ui.TextBox>[];
  if (boxes.isEmpty) {
    return LyricSweepLayout(
      sungEnd: 0,
      litRects: const [],
      activeTop: 0,
      activeBottom: 0,
      edgeX: rtl ? width : 0,
      hasActive: false,
    );
  }
  final last = boxes.last;
  final activeTop = last.top;
  final activeBottom = last.bottom;
  var edgeX = rtl ? width : 0.0;
  for (final b in boxes) {
    if (b.top < activeBottom - 0.01 && b.bottom > activeTop + 0.01) {
      if (rtl) {
        if (b.left < edgeX) edgeX = b.left;
      } else if (b.right > edgeX) {
        edgeX = b.right;
      }
    }
  }
  final litRects = <ui.Rect>[];
  for (final m in paragraph.computeLineMetrics()) {
    final lineTop = m.baseline - m.ascent;
    final lineBottom = m.baseline + m.descent;
    if (lineTop < activeTop - 0.5) {
      litRects.add(Rect.fromLTRB(0, lineTop, width, lineBottom));
    }
  }
  if (rtl) {
    if (edgeX < width) {
      litRects.add(Rect.fromLTRB(edgeX, activeTop, width, activeBottom));
    }
  } else if (edgeX > 0) {
    litRects.add(Rect.fromLTRB(0, activeTop, edgeX, activeBottom));
  }
  return LyricSweepLayout(
    sungEnd: end,
    litRects: litRects,
    activeTop: activeTop,
    activeBottom: activeBottom,
    edgeX: edgeX,
    hasActive: true,
  );
}

/// [computeLyricSweepLayout] from raw words (builds the char ranges first).
@visibleForTesting
LyricSweepLayout computeLyricSweepLayoutForWords({
  required ui.Paragraph paragraph,
  required String text,
  required List<m.LyricWord> words,
  required int ms,
  required double width,
  required bool rtl,
}) => computeLyricSweepLayout(
  paragraph: paragraph,
  ranges: _charRanges(text, words),
  textLength: text.length,
  ms: ms,
  width: width,
  rtl: rtl,
);

/// Whether a 200ms rewind should cancel an in-flight exit. Compares monotonic
/// wall time only — never the song position — so it works at any timestamp.
@visibleForTesting
bool lyricExitShouldRewind({
  required int exitStartWall,
  required int nowWall,
  required int hysteresisMs,
}) {
  final d = nowWall - exitStartWall;
  return d >= 0 && d <= hysteresisMs;
}

/// Row alignment for spatial duet staging. Only a track that actually has a
/// `duetRight` line opts in (solo tracks keep the plain left layout, even
/// for parenthetical lines), and RTL text always stays right-aligned.
@visibleForTesting
TextAlign lyricRowAlign({
  required String? agent,
  required String text,
  required bool mainRtl,
  required bool hasDuetRight,
}) {
  if (mainRtl) return TextAlign.right;
  if (!hasDuetRight) return TextAlign.left;
  return switch (lm.vocalRoleForAgentText(agent, text)) {
    lm.VocalRole.duetRight => TextAlign.right,
    lm.VocalRole.unisonCenter => TextAlign.center,
    _ => TextAlign.left,
  };
}

/// Whether a row keeps the karaoke [_WordSweep] (active or exiting, non-browse,
/// original script, word-synced). Exposed for tests.
@visibleForTesting
bool lyricRowUsesSweep({
  required bool active,
  required bool exiting,
  required bool scrolling,
  required LyricMode mode,
  required bool hasWords,
}) => (active || exiting) && !scrolling && mode != LyricMode.trans && hasWords;

/// Paints the dim line, then the bright line clipped per visual line to the
/// sung prefix, with a soft leading-edge glow confined to the active line.
class _SweepPainter extends CustomPainter {
  _SweepPainter({
    required this.lit,
    required this.dim,
    required this.ranges,
    required this.textLength,
    required this.ms,
    required this.width,
    required this.rtl,
    required this.glow,
    required this.reduceMotion,
  }) : _layout = computeLyricSweepLayout(
         paragraph: lit,
         ranges: ranges,
         textLength: textLength,
         ms: ms,
         width: width,
         rtl: rtl,
       );

  final ui.Paragraph lit, dim;
  final List<LyricCharRange> ranges;
  final int textLength;
  final int ms;
  final double width;
  final bool rtl;
  final double glow;
  final bool reduceMotion;
  final LyricSweepLayout _layout;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawParagraph(dim, Offset.zero);
    final layout = _layout;
    if (layout.hasActive && layout.litRects.isNotEmpty) {
      canvas.save();
      final clip = ui.Path();
      for (final r in layout.litRects) {
        clip.addRect(r);
      }
      canvas.clipPath(clip);
      canvas.drawParagraph(lit, Offset.zero);
      canvas.restore();
    }

    final edge = layout.edgeX;
    if (!reduceMotion &&
        glow > 0.01 &&
        layout.hasActive &&
        edge > 0 &&
        edge < size.width) {
      const band = 18.0;
      final top = layout.activeTop;
      final bottom = layout.activeBottom;
      final rect = Rect.fromLTRB(edge - band, top, edge + band, bottom);
      final shader = ui.Gradient.linear(
        Offset(edge - band, top),
        Offset(edge + band, top),
        [
          white.withValues(alpha: 0),
          white.withValues(alpha: 0.45 * glow),
          white.withValues(alpha: 0),
        ],
        const [0, 0.5, 1],
      );
      canvas.drawRect(
        rect,
        Paint()
          ..shader = shader
          ..blendMode = BlendMode.plus,
      );
    }
  }

  @override
  bool shouldRepaint(_SweepPainter old) =>
      old.ms != ms ||
      old.glow != glow ||
      old.lit != lit ||
      old.rtl != rtl ||
      old.width != width ||
      old.reduceMotion != reduceMotion;
}

// ───────────── 播放队列 / 相似歌曲 ─────────────

class _QueuePanel extends StatefulWidget {
  const _QueuePanel({required this.showDur});
  final bool showDur;

  @override
  State<_QueuePanel> createState() => _QueuePanelState();
}

class _QueuePanelState extends State<_QueuePanel> {
  final _filter = TextEditingController();
  final _focus = FocusNode();
  String _query = '';

  @override
  void dispose() {
    _filter.dispose();
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onEscape() {
    if (_filter.text.isNotEmpty) {
      _filter.clear();
      setState(() => _query = '');
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _saveQueue() async {
    final app = context.appRead;
    final l = context.l10n;
    final name = await askName(
      context,
      title: l.queueSavePlaylist,
      placeholder: l.menuPlaylistNamePlaceholder,
      action: l.actionSave,
      icon: 'plus',
    );
    if (name != null) await app.saveQueueAsPlaylist(name);
  }

  Widget _roundBtn({
    Key? key,
    required String tip,
    required Widget child,
    required VoidCallback onTap,
  }) => Tap(
    key: key,
    tip: tip,
    tipOnCover: true,
    onTap: onTap,
    builder: (_, h, p) => AnimatedContainer(
      duration: fast,
      width: 40,
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: p ? wa(0.04) : (h ? wa(0.12) : wa(0.08)),
      ),
      child: child,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final l = context.l10n;
    final items = app.upNext;
    final q = _query.trim().toLowerCase();
    final indexed = [for (final (i, t) in items.indexed) (i, t)];
    final visible = q.isEmpty
        ? indexed
        : [
            for (final e in indexed)
              if ('${e.$2.title} ${e.$2.artist} ${e.$2.album}'
                  .toLowerCase()
                  .contains(q))
                e,
          ];
    final locked = app.queueLocked;
    final canReorder = !locked && q.isEmpty && items.length > 1;
    final wide = items.any((t) => t.mv);
    final offset = app.index + 1;

    Widget row(int displayIndex, (int, Track) entry) => KeyedSubtree(
      key: ObjectKey(entry.$2),
      child: FadeIn(
        delay: math.min(displayIndex, 8) * 30,
        child: _NpRow(
          track: entry.$2,
          wide: wide,
          showDur: widget.showDur,
          onTap: () => app.playQueueAt(offset + entry.$1),
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            tx(l.npUpNext, 13, w: w700, f: F.semi, c: wa(0.6)),
            const Spacer(),
            if (items.isNotEmpty)
              _roundBtn(
                key: const ValueKey('queue-save'),
                tip: l.queueSavePlaylist,
                onTap: _saveQueue,
                child: const Ico('plus', size: 20, color: white),
              ),
            const SizedBox(width: 8),
            _roundBtn(
              key: const ValueKey('queue-lock'),
              tip: locked ? l.queueUnlock : l.queueLock,
              onTap: app.toggleQueueLock,
              child: SvgPicture.asset(
                'assets/icons/20/${locked ? 'lock' : 'lock-open'}.svg',
                width: 20,
                height: 20,
                colorFilter: ColorFilter.mode(
                  locked ? accentOnDark : white,
                  BlendMode.srcIn,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        FilterPill(
          controller: _filter,
          focusNode: _focus,
          placeholder: l.queueFilterPlaceholder,
          width: 240,
          height: 36,
          onChanged: (v) => setState(() => _query = v),
          onEscape: _onEscape,
        ),
        const SizedBox(height: 14),
        Expanded(
          child: items.isEmpty
              ? Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: tx(l.npQueueEmpty, 15, w: w600, c: wa(0.5)),
                )
              : visible.isEmpty
              ? Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: tx(
                    l.libraryNoMatch(_filter.text),
                    15,
                    w: w600,
                    c: wa(0.5),
                  ),
                )
              : Transform.translate(
                  offset: const Offset(-10, 0),
                  child: ScrollEdgeFade(
                    child: ScrollConfiguration(
                      behavior: const NoBars(),
                      child: canReorder
                          ? CustomScrollView(
                              slivers: [
                                SliverPadding(
                                  padding: const EdgeInsets.only(bottom: 40),
                                  sliver: SliverReorderableList(
                                    itemCount: items.length,
                                    onReorderItem: (oldIndex, newIndex) {
                                      app.moveQueueTrack(
                                        oldIndex + offset,
                                        newIndex + offset,
                                      );
                                    },
                                    itemBuilder: (context, i) =>
                                        row(i, (i, items[i])),
                                  ),
                                ),
                              ],
                            )
                          : ListView.builder(
                              padding: const EdgeInsets.only(bottom: 40),
                              itemCount: visible.length,
                              itemBuilder: (context, i) =>
                                  row(i, visible[i]),
                            ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

class _NpList extends StatelessWidget {
  const _NpList({
    required this.label,
    required this.items,
    required this.empty,
    required this.showDur,
    required this.onTap,
  });
  final String label, empty;
  final List<Track> items;
  final bool showDur;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        tx(label, 13, w: w700, f: F.semi, c: wa(0.6)),
        const SizedBox(height: 14),
        Expanded(
          child: items.isEmpty
              ? Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: tx(empty, 15, w: w600, c: wa(0.5)),
                )
              // 整个列表左移 10，让 hover 底色的左边和标题对齐；
              // 移的是列表本身，裁剪边界跟着走，不会切掉底色
              : Transform.translate(
                  offset: const Offset(-10, 0),
                  child: ScrollEdgeFade(
                    // 正在播放页不显示滚动条
                    child: ScrollConfiguration(
                      behavior: const NoBars(),
                      child: ListView.builder(
                        padding: const EdgeInsets.only(bottom: 40),
                        itemCount: items.length,
                        itemBuilder: (context, i) => FadeIn(
                          delay: math.min(i, 8) * 30,
                          child: _NpRow(
                            track: items[i],
                            wide: items.any((t) => t.mv),
                            showDur: showDur,
                            onTap: () => onTap(i),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

class _NpRow extends StatelessWidget {
  const _NpRow({
    required this.track,
    required this.wide,
    required this.showDur,
    required this.onTap,
  });
  final Track track;

  /// 列表里有 MV 时封面位按 16:9 留 80 宽，否则就是 45 的方形封面，靠左和标题对齐。
  final bool wide;
  final bool showDur;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = track;
    return Tap(
      onDoubleTap: onTap,
      onMenu: (p) => showMenu(context, p, trackMenu(context, t)),
      builder: (_, h, _) => AnimatedContainer(
        duration: fast,
        // 封面四周都留 10：45 + 10 × 2
        height: 65,
        width: 792,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: squircle(14, color: h ? ba(0.16) : ba(0)),
        child: Row(
          children: [
            // 播放按钮放在封面上：和其他列表一样在行首，时长照常显示
            Stack(
              alignment: Alignment.centerLeft,
              children: [
                SizedBox(
                  width: wide ? 80 : 45,
                  height: 45,
                  child: t.mv
                      ? Stack(
                          children: [
                            Cover(t.cover, w: 80, h: 45, r: 8),
                            Positioned(
                              left: 4,
                              top: 4,
                              child: Container(
                                width: 22,
                                height: 12,
                                alignment: Alignment.center,
                                decoration: squircle(3, color: ba(0.7)),
                                child: tx('MV', 8, w: w800, c: white),
                              ),
                            ),
                          ],
                        )
                      : Align(
                          alignment: Alignment.centerLeft,
                          child: Cover(t.cover, w: 45, h: 45, r: 8),
                        ),
                ),
                Positioned.fill(
                  child: IgnorePointer(
                    ignoring: !h,
                    child: AnimatedOpacity(
                      duration: fast,
                      opacity: h ? 1 : 0,
                      child: Tap(
                        tip: context.l10n.actionPlay,
                        tipOnCover: true,
                        onTap: onTap,
                        builder: (_, _, _) => Align(
                          alignment: Alignment.centerLeft,
                          child: Container(
                            width: t.mv ? 80 : 45,
                            height: 45,
                            decoration: squircle(8, color: ba(0.4)),
                            alignment: Alignment.center,
                            child: const Ico('play', size: 20, color: white),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  RatedTitle(
                    t.title,
                    t.ref?.contentRating,
                    style: ts(15, w: w700, c: white),
                    onCover: true,
                  ),
                  const SizedBox(height: 5),
                  LinkText(
                    [
                      ...joinLinks([artistLinks(context.app, t)]),
                    ],
                    hover: white,
                    style: ts(12, w: w600, c: wa(0.6)),
                  ),
                ],
              ),
            ),
            if (showDur) tx(t.dur, 13, w: w600, c: wa(0.55), tnum: true),
          ],
        ),
      ),
    );
  }
}

// ───────────── 底部播放条（封面色上） ─────────────

class _BottomBar extends StatelessWidget {
  const _BottomBar();

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        // 收起在最左（定稿 v33）
        _CoverSeg(
          icon: 'chevron-down',
          tip: context.l10n.actionCollapse,
          color: white,
          onTap: app.closeNowPlaying,
        ),
        const SizedBox(width: 8),
        // Keep 10 Hz progress repaints inside the small control.
        const Expanded(child: RepaintBoundary(child: _Progress())),
        const SizedBox(width: 8),
        _CoverSeg(
          icon: 'shuffle',
          tip: context.l10n.actionShuffle,
          color: app.shuffle ? accentOnDark : white,
          dot: app.shuffle,
          onTap: app.toggleShuffle,
        ),
        const SizedBox(width: 8),
        const _WhiteControls(),
        const SizedBox(width: 8),
        _CoverSeg(
          icon: 'repeat',
          tip: switch (app.repeatMode) {
            RepeatMode.off => context.l10n.miniRepeatOff,
            RepeatMode.all => context.l10n.miniRepeatOn,
            RepeatMode.one => context.l10n.miniRepeatOne,
          },
          color: app.repeatMode == RepeatMode.off ? wa(0.5) : white,
          dot: app.repeatMode == RepeatMode.one,
          onTap: app.toggleRepeat,
        ),
        const SizedBox(width: 8),
        _CoverSeg(
          icon: app.isLiked ? 'heart-filled' : 'heart',
          tip: app.isLiked
              ? context.l10n.actionUnlike
              : context.l10n.actionLike,
          color: app.isLiked ? heart : white,
          onTap: app.toggleLike,
          pop: app.isLiked,
        ),
        const SizedBox(width: 8),
        VolumeSeg(
          width: 58,
          base: 72,
          radius: 24,
          bg: ba(0.22),
          fill: white,
          onCover: true,
        ),
        const SizedBox(width: 8),
        // More: sleep timer and so on; the menu opens upwards
        Builder(
          builder: (ctx) => _CoverSeg(
            icon: 'more',
            tip: context.l10n.actionMore,
            color: white,
            onTap: () {
              final box = ctx.findRenderObject() as RenderBox;
              showMenu(
                ctx,
                // No room on the right: align the menu's right edge with the button's
                box.localToGlobal(Offset(box.size.width + 2, -6)),
                npMoreMenu(ctx, onLyricsControl: () => _showLyricsControl(ctx)),
                above: true,
              );
            },
          ),
        ),
      ],
    );
  }
}

class _CoverSeg extends StatelessWidget {
  const _CoverSeg({
    required this.icon,
    required this.tip,
    required this.color,
    required this.onTap,
    this.dot = false,
    this.pop,
  });
  final String icon, tip;
  final Color color;
  final bool dot;
  final bool? pop;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    Widget ico = Ico(icon, size: 24, color: color);
    if (pop != null) {
      ico = TweenAnimationBuilder<double>(
        key: ValueKey(pop),
        tween: Tween(begin: pop! ? 1.4 : 0.8, end: 1),
        duration: const Duration(milliseconds: 420),
        curve: bouncy,
        builder: (_, s, c) => Transform.scale(scale: s, child: c),
        child: ico,
      );
    }
    return Tap(
      key: ValueKey('np-seg-$icon'),
      tip: tip,
      tipOnCover: true,
      onTap: onTap,
      builder: (_, h, p) => AnimatedContainer(
        duration: fast,
        width: 58,
        height: 72,
        decoration: squircle(24, color: h ? ba(0.42) : ba(0.22)),
        child: Stack(
          alignment: Alignment.center,
          children: [
            PressScale(pressed: p, down: 0.86, child: ico),
            Positioned(
              top: 54,
              child: AnimatedScale(
                scale: dot ? 1 : 0,
                duration: const Duration(milliseconds: 260),
                curve: bouncy,
                child: Container(
                  width: 4,
                  height: 4,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WhiteControls extends StatelessWidget {
  const _WhiteControls();

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    Widget b(
      String icon,
      String tip,
      double size,
      double w,
      VoidCallback onTap,
    ) => Tap(
      key: ValueKey('np-ctl-$icon'),
      tip: tip,
      tipOnCover: true,
      onTap: onTap,
      // Sketch 组件 NP Bar「Button Hover」：58×72，圆角 24，#000 12%
      builder: (_, h, p) => AnimatedContainer(
        duration: fast,
        width: w,
        height: 72,
        alignment: Alignment.center,
        decoration: squircle(24, color: h ? ba(0.12) : ba(0)),
        child: PressScale(
          pressed: p,
          down: 0.86,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            transitionBuilder: (c, a) => ScaleTransition(
              scale: a,
              child: FadeTransition(opacity: a, child: c),
            ),
            child: Ico(icon, key: ValueKey(icon), size: size, color: darkInk),
          ),
        ),
      ),
    );
    return Container(
      width: 174,
      height: 72,
      clipBehavior: Clip.antiAlias,
      decoration: squircle(24, color: white),
      child: Row(
        children: [
          b('previous', context.l10n.actionPrev, 28, 58, app.prev),
          b(
            app.playing ? 'pause' : 'play',
            app.playing ? context.l10n.actionPause : context.l10n.actionPlay,
            36,
            58,
            app.togglePlay,
          ),
          b('next', context.l10n.actionNext, 28, 58, app.next),
        ],
      ),
    );
  }
}

class _Progress extends StatelessWidget {
  const _Progress();

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    return SizedBox(
      height: 72,
      child: LayoutBuilder(
        builder: (context, box) {
          final w = box.maxWidth;
          return ValueListenableBuilder<double>(
            valueListenable: app.pos,
            builder: (context, _, _) {
              final prog = app.progress;
              final duration = app.playbackDuration;
              Widget labels(Color c) => Stack(
                children: [
                  Positioned(
                    left: 25,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: tx(
                        fmtTime(app.position),
                        14,
                        w: w700,
                        c: c,
                        tnum: true,
                      ),
                    ),
                  ),
                  Positioned(
                    right: 24,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: tx(
                        fmtTime(duration),
                        14,
                        w: w700,
                        c: c,
                        tnum: true,
                      ),
                    ),
                  ),
                ],
              );
              return Scrubber(
                onChanged: app.scrub,
                onCommit: app.seek,
                builder: (_, at, dragging) => TipAnchor(
                  text: fmtTime((at ?? 0) * duration),
                  show: at != null && !dragging,
                  onCover: true,
                  dx: (at ?? 0) * w,
                  child: ClipRSuperellipse(
                    borderRadius: BorderRadius.circular(24),
                    child: Container(
                      color: ba(0.22),
                      child: Stack(
                        children: [
                          Positioned(
                            left: 0,
                            top: 0,
                            bottom: 0,
                            width: w * prog,
                            child: Container(color: white),
                          ),
                          if (at != null && !dragging && at > prog)
                            Positioned(
                              left: w * prog,
                              top: 0,
                              bottom: 0,
                              width: w * (at - prog),
                              child: Container(color: wa(0.25)),
                            ),
                          if (dragging)
                            Positioned(
                              left: w * prog - 1,
                              top: 14,
                              bottom: 14,
                              width: 2,
                              child: Container(
                                decoration: squircle(1, color: accentOnDark),
                              ),
                            )
                          else if (at != null)
                            Positioned(
                              left: w * at - 1,
                              top: 0,
                              bottom: 0,
                              width: 2,
                              child: Container(color: white),
                            ),
                          // 时间画两层：底层白字；黑字只在白色进度条盖住的范围里
                          // 显示。进度边缘压在某个数字中间时，数字一半黑一半白。
                          Positioned.fill(child: labels(white)),
                          Positioned(
                            left: 0,
                            top: 0,
                            bottom: 0,
                            width: w * prog,
                            child: ClipRect(
                              child: OverflowBox(
                                alignment: Alignment.centerLeft,
                                minWidth: w,
                                maxWidth: w,
                                child: labels(darkInk),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}

// ───────────── 歌词控制面板 ─────────────

/// 打开歌词控制面板（来源切换 / 时间偏移 / 手动搜索 / 导出 lrc）。
void _showLyricsControl(BuildContext context) {
  final app = context.app;
  showDialogCard(
    context,
    title: app.lyricsSourceLabel.isEmpty
        ? context.l10n.lyricsControlTitle
        : app.lyricsSourceLabel,
    width: 420,
    body: (close) => _LyricsControlDialog(close: close),
  );
}

class _LyricsControlDialog extends StatefulWidget {
  const _LyricsControlDialog({required this.close});
  final VoidCallback close;

  @override
  State<_LyricsControlDialog> createState() => _LyricsControlDialogState();
}

class _LyricsControlDialogState extends State<_LyricsControlDialog> {
  late final TextEditingController _title;
  late final TextEditingController _artist;
  late final FocusNode _titleFocus;
  late final FocusNode _artistFocus;

  @override
  void initState() {
    super.initState();
    // read (not depend) so this is legal in initState.
    final t = context.appRead.track;
    _title = TextEditingController(text: t.title);
    _artist = TextEditingController(text: t.artist);
    _titleFocus = FocusNode();
    _artistFocus = FocusNode();
  }

  @override
  void dispose() {
    _title.dispose();
    _artist.dispose();
    _titleFocus.dispose();
    _artistFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final l = context.l10n;
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final syncLabel = app.lyricsWordSynced
            ? l.lyricsWordSynced
            : (app.hasLyrics ? l.lyricsLineSynced : l.lyricsPlainText);
        final isLocal = app.track.ref?.source == 'local';
        return ScrollEdgeFade(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(syncLabel, style: ts(14, c: P.muted)),
                const SizedBox(height: 16),
                Text(
                  l.lyricsModeTitle,
                  style: ts(15, w: w700, f: F.semi),
                ),
                const SizedBox(height: 8),
                LayoutBuilder(
                  builder: (context, box) => Segmented(
                    labels: [
                      l.lyricsModeOriginal,
                      l.lyricsModeBoth,
                      l.lyricsModeTranslation,
                    ],
                    selected: app.lyricMode.index,
                    width: box.maxWidth,
                    onChanged: (i) => app.setLyricMode(LyricMode.values[i]),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l.lyricsRomanization,
                        style: ts(14, c: P.ink),
                      ),
                    ),
                    Toggle(
                      value: app.showRomanization,
                      onChanged: app.setShowRomanization,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l.lyricsTextScale,
                        style: ts(14, c: P.ink),
                      ),
                    ),
                    _StepBtn(
                      label: '−',
                      onTap: () => app.setLyricTextScale(
                        app.lyricTextScale - 0.1,
                      ),
                    ),
                    const SizedBox(width: 8),
                    SizedBox(
                      width: 44,
                      child: Center(
                        child: Text(
                          app.lyricTextScale.toStringAsFixed(1),
                          style: ts(14, c: P.ink, tnum: true),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _StepBtn(
                      label: '+',
                      onTap: () => app.setLyricTextScale(
                        app.lyricTextScale + 0.1,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        l.lyricsAutoHide,
                        style: ts(14, c: P.ink),
                      ),
                    ),
                    Toggle(
                      value: app.lyricAutoHide,
                      onChanged: app.setLyricAutoHide,
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                Btn(
                  label: l.lyricsTryAnotherSource,
                  icon: 'repeat',
                  expand: true,
                  kind: BtnKind.secondary,
                  onTap: () {
                    app.retryLyricsNextSource();
                    widget.close();
                  },
                ),
                const SizedBox(height: 20),
                Text(
                  l.lyricsTimingOffset,
                  style: ts(15, w: w700, f: F.semi),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    _StepBtn(
                      label: '−',
                      onTap: () => app.adjustLyricsOffset(-250),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Center(
                        child: Text(
                          l.lyricsOffset(
                            (app.currentLyricsOffset / 1000).toStringAsFixed(2),
                          ),
                          style: ts(15, c: P.ink, tnum: true),
                        ),
                      ),
                    ),
                    _StepBtn(
                      label: '+',
                      onTap: () => app.adjustLyricsOffset(250),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Btn(
                    label: l.lyricsReset,
                    size: BtnSize.s,
                    kind: BtnKind.secondary,
                    onTap: () => app.setLyricsOffset(app.track.key, 0),
                  ),
                ),
                const SizedBox(height: 20),
                Text(
                  l.lyricsManualSearch,
                  style: ts(15, w: w700, f: F.semi),
                ),
                const SizedBox(height: 8),
                _FieldShell(
                  focus: _titleFocus,
                  child: InputBox(
                    controller: _title,
                    focusNode: _titleFocus,
                    placeholder: l.lyricsTitlePlaceholder,
                  ),
                ),
                const SizedBox(height: 8),
                _FieldShell(
                  focus: _artistFocus,
                  child: InputBox(
                    controller: _artist,
                    focusNode: _artistFocus,
                    placeholder: l.lyricsArtistPlaceholder,
                  ),
                ),
                const SizedBox(height: 12),
                Btn(
                  label: l.lyricsSearch,
                  icon: 'search',
                  expand: true,
                  kind: BtnKind.primary,
                  onTap: () {
                    app.searchLyricsWithQuery(_title.text, _artist.text);
                    widget.close();
                  },
                ),
                if (isLocal && app.hasLyrics) ...[
                  const SizedBox(height: 12),
                  Btn(
                    label: l.lyricsSaveAsLrc,
                    icon: 'download',
                    expand: true,
                    kind: BtnKind.secondary,
                    onTap: () async {
                      final ok = await app.saveCurrentLyricsAsLrc();
                      if (!context.mounted) return;
                      showToast(
                        ok
                            ? l.lyricsSavedToast('song.lrc')
                            : l.lyricsSaveFailedToast,
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 输入框外壳：点一下聚焦，聚焦时底色变亮。
class _FieldShell extends StatelessWidget {
  const _FieldShell({required this.focus, required this.child});
  final FocusNode focus;
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: focus,
    builder: (_, _) => GestureDetector(
      onTap: focus.requestFocus,
      child: AnimatedContainer(
        duration: fast,
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: squircle(
          20,
          color: P.dark
              ? (focus.hasFocus ? wa(0.14) : wa(0.08))
              : (focus.hasFocus ? ba(0.10) : ba(0.06)),
        ),
        alignment: Alignment.centerLeft,
        child: child,
      ),
    ),
  );
}

class _StepBtn extends StatelessWidget {
  const _StepBtn({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tap(
      onTap: onTap,
      builder: (_, h, _) => AnimatedContainer(
        duration: fast,
        width: 44,
        height: 36,
        alignment: Alignment.center,
        decoration: squircle(
          10,
          color: P.dark
              ? (h ? wa(0.16) : wa(0.10))
              : (h ? ba(0.10) : ba(0.06)),
        ),
        child: Text(label, style: ts(18, c: P.dark ? white : P.ink)),
      ),
    );
  }
}
