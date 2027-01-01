import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'data.dart';
import 'l10n/l10n.dart';
import 'music/models.dart' as m;
import 'music/source.dart' show Op;
import 'pages/common.dart' show askName, confirmAction;
import 'pages/playlist_transfer.dart'
    show exportPlaylistCsv, exportPlaylistM3u, pickLocalPlaylistCover;
import 'pages/track_properties.dart' show showTrackProperties;
import 'state.dart';
import 'ui.dart';

// 右键菜单：歌曲、专辑、歌单、艺人。

/// 歌曲右键菜单。[playlist] 是右键时所在、而且是自己的歌单 id（能从里面删歌）；
/// [onRemoved] 在删掉之后调用，让歌单页把这一行拿掉。
///
/// 来源里的歌：应用自带的条目按源支持的操作出现，插件还可以用 trackMenu
/// 加自己的条目（点了调 menuAction）、按 id 藏起自带的条目。
MenuSpec trackMenu(
  BuildContext context,
  Track t, {
  String playlist = '',
  VoidCallback? onRemoved,
}) {
  final r = t.ref;
  if (r == null) return const MenuSpec(groups: []);
  final app = context.appRead;
  final l = context.l10n;
  final s = app.sources[r.source];
  bool can(String op) => s?.can(op) ?? false;
  final localSource = r.source == 'local';
  final localPlaylist = localSource && app.hasLocalPlaylist(playlist);
  final liked = app.liked.contains(t.key);
  final albumRoute = app.albumRouteOf(t);
  final artists = [
    for (final a in r.artists)
      if (app.artistRouteFor(r.source, a.id) case final route?) (a.name, route),
  ];
  void copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    showToast(l.stateCopied);
  }

  final url = r.url;
  final isWebLink = url.startsWith('http://') || url.startsWith('https://');
  final isLocal = r.source == 'local';
  // 菜单里能选中的是歌本身：直接用插件给的歌曲数据
  Future<MenuMore>? more;
  if (can(Op.trackMenu)) {
    more = s!
        .trackMenu(r, playlist: playlist)
        .timeout(const Duration(seconds: 2))
        .then(
          (m) => (
            groups: [
              [
                for (final e in m.items)
                  if (e.id.isNotEmpty && e.title.isNotEmpty)
                    MenuItem(
                      _icons.contains(e.icon) ? e.icon : 'plugin',
                      e.title,
                      danger: e.danger,
                      onTap: () => app.runMenuAction(e, t, playlist: playlist),
                    ),
              ],
            ],
            hide: m.hide,
          ),
        );
  }
  return MenuSpec(
    title: t.title,
    subtitle: t.artist,
    cover: t.cover,
    more: more,
    // 插件的条目放在「去哪儿」那组之后、删除之前
    moreAt: 3,
    groups: [
      [
        MenuItem(
          'play',
          l.actionPlay,
          id: 'play',
          onTap: () => app.playTrack(t),
        ),
        MenuItem(
          'next',
          l.menuPlayNext,
          id: 'next',
          onTap: () {
            app.addNext(t);
            showToast(l.menuAddedNext);
          },
        ),
        MenuItem(
          'queue',
          l.menuAddToQueue,
          id: 'queue',
          onTap: () {
            app.addToQueue(t);
            showToast(l.menuAddedToQueue);
          },
        ),
      ],
      [
        if (can(Op.like))
          MenuItem(
            liked ? 'heart-filled' : 'heart',
            liked ? l.actionUnlike : l.actionLike,
            id: 'like',
            onTap: () => app.toggleLike(t),
          ),
        if (can(Op.addToPlaylist) || localSource)
          MenuItem(
            'plus',
            l.menuAddToPlaylist,
            id: 'addToPlaylist',
            subSplit: can(Op.createPlaylist) || localSource,
            subLoad: () async => [
              if (can(Op.createPlaylist) || localSource)
                MenuItem(
                  'plus',
                  l.menuCreatePlaylist,
                  onTap: () async {
                    final name = await askName(
                      context,
                      title: l.menuCreatePlaylist,
                      placeholder: l.menuPlaylistNamePlaceholder,
                      action: l.menuCreateAndAdd,
                    );
                    if (name != null) app.createPlaylistWith(t, name);
                  },
                ),
              for (final p in await app.editablePlaylists(r.source))
                if (p.id != playlist)
                  MenuItem(
                    'music',
                    p.name,
                    onTap: () => app.addToPlaylist(t, p),
                  ),
            ],
          ),
      ],
      [
        if (albumRoute != null)
          MenuItem(
            'music',
            l.npViewAlbum,
            id: 'album',
            onTap: () => app.open(albumRoute),
          ),
        if (artists.length == 1)
          MenuItem(
            'user',
            l.npViewArtist,
            id: 'artist',
            onTap: () => app.open(artists.first.$2),
          )
        else if (artists.length > 1)
          MenuItem(
            'user',
            l.npViewArtist,
            id: 'artist',
            subSplit: false,
            sub: [
              for (final (name, route) in artists)
                MenuItem('user', name, onTap: () => app.open(route)),
            ],
          ),
        if (can(Op.similar))
          MenuItem(
            'broadcast',
            l.menuPlaySimilar,
            id: 'similar',
            onTap: () => app.playSimilar(t),
          ),
        // 只有电台里的歌能「不喜欢」（告诉电台以后少推荐）
        if (app.canDislike(t) &&
            app.station?.$1 == r.source &&
            app.queue.any((x) => x.key == t.key))
          MenuItem(
            'thumbs-down',
            l.menuDislike,
            id: 'dislike',
            onTap: () => app.dislike(t),
          ),
      ],
      [
        MenuItem(
          '',
          l.menuCopyTitle,
          id: 'copyTitle',
          onTap: () => copy(t.title),
        ),
        MenuItem(
          '',
          l.menuCopyArtist,
          id: 'copyArtist',
          onTap: () => copy(t.artist),
        ),
        if (isWebLink)
          MenuItem('', l.menuCopyLink, id: 'copyLink', onTap: () => copy(url)),
        if (isLocal)
          MenuItem('', l.menuCopyPath, id: 'copyPath', onTap: () => copy(r.id)),
        MenuItem(
          'info',
          l.menuProperties,
          id: 'properties',
          onTap: () => showTrackProperties(context, t),
        ),
        if (isLocal)
          MenuItem(
            'eye-off',
            l.menuHideTrack,
            id: 'hideTrack',
            onTap: () {
              app.hideTrack(t);
              showToast(l.toastTrackHidden);
            },
          ),
      ],
      [
        if (playlist.isNotEmpty &&
            (can(Op.removeFromPlaylist) || localPlaylist))
          MenuItem(
            'close',
            l.menuRemoveFromPlaylist,
            id: 'remove',
            danger: true,
            onTap: () async {
              if (await app.removeFromPlaylist(t, playlist)) onRemoved?.call();
            },
          ),
      ],
    ],
  );
}

/// 应用自带的图标名，插件条目只能用这些。
const _icons = {
  'arrow-left',
  'arrow-right',
  'broadcast',
  'check-circle',
  'check',
  'clock',
  'close', //
  'compass', 'edit', 'grid', 'heart-filled', 'heart', 'home',
  'info',
  'library',
  'mcp',
  'more',
  'music',
  'mute',
  'next',
  'pause',
  'play',
  'plugin',
  'plus-circle', 'plus', 'previous', 'queue', 'repeat', 'search',
  'settings', 'shuffle', 'thumbs-down', 'trending', 'user', 'volume',
};

/// 专辑的菜单：播放、随机播放、收藏（源支持时）、查看艺人。
MenuSpec albumMenu(BuildContext context, Album al) {
  final app = context.appRead;
  final l = context.l10n;
  final i = al.id.indexOf('/');
  final src = al.id.startsWith('@') && i > 1
      ? app.sources[al.id.substring(1, i)]
      : null;
  final saved = app.savedAlbums.contains(al.id);
  return MenuSpec(
    title: al.title,
    subtitle: al.artist,
    cover: al.cover,
    groups: [
      [
        MenuItem(
          'play',
          l.actionPlay,
          onTap: () => app.playAlbumById(al.id, shuffled: false),
        ),
        MenuItem(
          'shuffle',
          l.actionShuffle,
          onTap: () => app.playAlbumById(al.id, shuffled: true),
        ),
      ],
      [
        if (src != null && src.can(Op.saveAlbum))
          MenuItem(
            saved ? 'heart-filled' : 'heart',
            saved ? l.actionUnsave : l.actionSaveAlbum,
            onTap: () => app.toggleSaveAlbum(al),
          ),
        if (al.artistRoute.isNotEmpty)
          MenuItem(
            'user',
            l.npViewArtist,
            onTap: () => app.open(al.artistRoute),
          ),
      ],
    ],
  );
}

/// Album menu for a source [m.Album] model.
MenuSpec remoteAlbumMenu(
  BuildContext context,
  String source,
  m.Album al, {
  String artistFallback = '',
}) {
  final app = context.appRead;
  final id = '@$source/${al.id}';
  final existing = app.albumOf(id);
  if (existing != null) return albumMenu(context, existing);
  final first = al.artists.firstOrNull;
  final artist = al.artists.isNotEmpty
      ? al.artists.map((x) => x.name).join(', ')
      : artistFallback;
  return albumMenu(
    context,
    Album(
      id: id,
      title: al.name,
      artist: artist,
      cover: al.imageUrl,
      year: al.year ?? 0,
      released: DateTime.tryParse(al.released),
      copyright: al.copyright,
      contentRating: al.contentRating,
      spine: 42,
      artistImage: first?.imageUrl ?? '',
      artistRoute: first == null || first.id.isEmpty
          ? ''
          : AppState.remoteRoute('artist', source, first.id),
    ),
  );
}

/// 弹窗输入新歌单名并重命名，返回改后的名字。
Future<String?> renamePlaylistFlow(
  BuildContext context, {
  required String source,
  required String id,
  required String currentName,
}) async {
  final app = context.appRead;
  final l = context.l10n;
  final name = await askName(
    context,
    title: l.menuRenamePlaylist,
    placeholder: l.menuPlaylistNamePlaceholder,
    action: l.actionConfirm,
    initial: currentName,
    icon: 'edit',
  );
  if (name == null || name == currentName) return null;
  return await app.renamePlaylist(source, id, name) ? name : null;
}

/// 弹窗确认并删除歌单，成功返回 true。
Future<bool> deletePlaylistFlow(
  BuildContext context, {
  required String source,
  required String id,
  required String name,
}) async {
  final app = context.appRead;
  final l = context.l10n;
  final ok = await confirmAction(
    context,
    icon: 'trash',
    title: l.playlistDeleteConfirmTitle(name),
    message: l.playlistDeleteConfirmMessage,
    action: l.menuDeletePlaylist,
    danger: true,
  );
  if (!ok) return false;
  return app.deletePlaylist(source, id, name);
}

/// 歌单的菜单：播放、随机播放、收藏（支持时）。[onPlay] 把歌单放进队列并开始播放。
MenuSpec playlistMenu(
  BuildContext context, {
  required String title,
  required String meta,
  required String cover,
  required Future<void> Function() onPlay,
  Future<void> Function()? onShuffle,
  bool saved = false,
  VoidCallback? onToggleSave,
  VoidCallback? onRename,
  VoidCallback? onDelete,
  List<MenuItem> extra = const [],
}) {
  final app = context.appRead;
  final l = context.l10n;
  return MenuSpec(
    title: title,
    subtitle: meta,
    cover: cover,
    groups: [
      [
        MenuItem('play', l.actionPlay, onTap: onPlay),
        MenuItem(
          'shuffle',
          l.actionShuffle,
          onTap:
              onShuffle ??
              () async {
                await onPlay();
                if (!app.shuffle) app.toggleShuffle();
              },
        ),
      ],
      if (onToggleSave != null)
        [
          MenuItem(
            saved ? 'heart-filled' : 'heart',
            saved ? l.actionUnsave : l.actionSavePlaylist,
            onTap: onToggleSave,
          ),
        ],
      if (extra.isNotEmpty) extra,
      if (onRename != null || onDelete != null)
        [
          if (onRename != null)
            MenuItem('edit', l.menuRenamePlaylist, onTap: onRename),
          if (onDelete != null)
            MenuItem(
              'trash',
              l.menuDeletePlaylist,
              danger: true,
              onTap: onDelete,
            ),
        ],
    ],
  );
}

/// Playlist menu for a source [m.Playlist] model.
MenuSpec remotePlaylistMenu(
  BuildContext context,
  String source,
  m.Playlist pl, {
  String? meta,
}) {
  final app = context.appRead;
  final l = context.l10n;
  final s = app.sources[source];
  final canSave = s != null && s.can(Op.savePlaylist) && !pl.mine && !pl.fixed;
  final saved = app.savedPlaylists.contains(
    AppState.playlistKey(source, pl.id),
  );
  final localEditable = source == 'local' && app.hasLocalPlaylist(pl.id);
  final subtitle =
      meta ??
      (pl.subtitle.isNotEmpty
          ? pl.subtitle
          : (pl.owner.isNotEmpty
                ? pl.owner
                : (pl.trackCount > 0 ? l.countTracks(pl.trackCount) : '')));
  final editable = pl.mine && !pl.fixed;
  final local = localEditable ? app.localPlaylist(pl.id) : null;
  return playlistMenu(
    context,
    title: pl.name,
    meta: subtitle,
    cover: pl.imageUrl,
    onPlay: () => app.playPlaylist(source, pl.id, shuffled: false),
    onShuffle: () => app.playPlaylist(source, pl.id, shuffled: true),
    saved: saved,
    onToggleSave: canSave ? () => app.toggleSavePlaylist(source, pl) : null,
    extra: local == null
        ? const []
        : [
            MenuItem(
              local.pinned ? 'check' : 'plus',
              local.pinned ? l.menuUnpinPlaylist : l.menuPinPlaylist,
              onTap: () => app.setLocalPlaylistPinned(local.id, !local.pinned),
            ),
            MenuItem(
              'edit',
              l.menuChangeCover,
              onTap: () => pickLocalPlaylistCover(context, local.id),
            ),
            MenuItem(
              'download',
              l.menuExportM3u,
              onTap: () => exportPlaylistM3u(context, source, pl.id, pl.name),
            ),
            MenuItem(
              'download',
              l.menuExportCsv,
              onTap: () => exportPlaylistCsv(context, source, pl.id, pl.name),
            ),
          ],
    onRename:
        editable && (localEditable || (s?.can(Op.renamePlaylist) ?? false))
        ? () => renamePlaylistFlow(
            context,
            source: source,
            id: pl.id,
            currentName: pl.name,
          )
        : null,
    onDelete:
        editable && (localEditable || (s?.can(Op.deletePlaylist) ?? false))
        ? () => deletePlaylistFlow(
            context,
            source: source,
            id: pl.id,
            name: pl.name,
          )
        : null,
  );
}

/// Artist menu: play, shuffle, follow (when supported), view artist.
MenuSpec artistMenu(
  BuildContext context, {
  required String name,
  required String cover,
  String subtitle = '',
  String route = '',
  Future<void> Function()? onPlay,
  Future<void> Function()? onShuffle,
  bool following = false,
  VoidCallback? onToggleFollow,
}) {
  final app = context.appRead;
  final l = context.l10n;
  return MenuSpec(
    title: name,
    subtitle: subtitle,
    cover: cover,
    round: true,
    groups: [
      if (onPlay != null || onShuffle != null)
        [
          if (onPlay != null) MenuItem('play', l.actionPlay, onTap: onPlay),
          if (onShuffle != null)
            MenuItem('shuffle', l.actionShuffle, onTap: onShuffle),
        ],
      if (onToggleFollow != null || route.isNotEmpty)
        [
          if (onToggleFollow != null)
            MenuItem(
              following ? 'check' : 'plus',
              following ? l.actionUnfollow : l.actionFollow,
              onTap: onToggleFollow,
            ),
          if (route.isNotEmpty)
            MenuItem('user', l.npViewArtist, onTap: () => app.open(route)),
        ],
    ],
  );
}

/// Artist menu for a source artist.
MenuSpec remoteArtistMenu(
  BuildContext context,
  String source, {
  required String id,
  required String name,
  String cover = '',
  String subtitle = '',
  String? route,
  bool following = false,
  VoidCallback? onToggleFollow,
}) {
  final app = context.appRead;
  final resolvedRoute =
      route ?? (id.isEmpty ? '' : app.artistRouteFor(source, id) ?? '');
  return artistMenu(
    context,
    name: name,
    cover: cover,
    subtitle: subtitle,
    route: resolvedRoute,
    onPlay: () => app.playArtist(source, id: id, name: name, shuffled: false),
    onShuffle: () => app.playArtist(source, id: id, name: name, shuffled: true),
    following: following,
    onToggleFollow: onToggleFollow,
  );
}

// ───── Sleep timer ─────

/// Durations offered in the menu (minutes).
const sleepPresets = [15, 30, 45, 60, 90];

/// Time left: 1:05:09, 23:41.
String formatSleepLeft(Duration d) {
  final s = d.inSeconds;
  String two(int n) => n.toString().padLeft(2, '0');
  final h = s ~/ 3600, m = s % 3600 ~/ 60, sec = s % 60;
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

/// The "more" menu at the bottom right of Now Playing. Other playback options go here too.
MenuSpec npMoreMenu(BuildContext context, {VoidCallback? onLyricsControl}) {
  final app = context.appRead;
  final t = app.track;
  final spec = t.ref != null ? trackMenu(context, t) : null;
  final groups = <List<MenuItem>>[
    if (spec != null) ...spec.groups.where((g) => g.isNotEmpty),
  ];
  final songGroups = groups.length;
  final tail = <MenuItem>[];
  if (onLyricsControl != null) {
    tail.add(
      MenuItem('', context.l10n.lyricsControlTitle, onTap: onLyricsControl),
    );
  }
  tail.add(speedMenuItem(context));
  tail.add(sleepMenuItem(context));
  groups.add(tail);
  return MenuSpec(
    title: spec?.title,
    subtitle: spec?.subtitle,
    cover: spec?.cover,
    more: spec?.more,
    moreAt: spec == null
        ? null
        : (spec.moreAt ?? songGroups).clamp(0, songGroups),
    groups: groups,
  );
}

/// Playback speed submenu (0.5× … 2×), persisted in prefs.
MenuItem speedMenuItem(BuildContext context) {
  final app = context.appRead;
  final l = context.l10n;
  String label(double r) => '${r == r.roundToDouble() ? r.toInt() : r}×';
  return MenuItem(
    '',
    l.playbackSpeed,
    checked: app.playbackRate != 1.0,
    subGroups: [
      [
        for (final r in AppState.playbackRates)
          MenuItem(
            '',
            label(r),
            checked: app.playbackRate == r,
            onTap: () => app.setPlaybackRate(r),
          ),
      ],
    ],
  );
}

/// Sleep timer (a submenu, no icons): common durations, custom, after this track;
/// while it's on, the last group turns it off and shows the time left.
MenuItem sleepMenuItem(BuildContext context) {
  final app = context.appRead;
  final l = context.l10n;
  void start(int minutes) {
    app.setSleepTimer(Duration(minutes: minutes));
    showToast(l.toastSleepIn(minutes));
  }

  final left = app.sleepLeft;
  return MenuItem(
    '',
    l.sleepTimer,
    checked: app.sleepOn,
    subGroups: [
      [
        for (final n in sleepPresets)
          MenuItem('', l.sleepMinutes(n), onTap: () => start(n)),
        MenuItem(
          '',
          l.sleepCustom,
          onTap: () async {
            final v = await askName(
              context,
              title: l.sleepCustomTitle,
              placeholder: l.sleepCustomPlaceholder,
              action: l.sleepCustomAction,
              icon: 'clock',
              maxLength: 3,
            );
            final n = int.tryParse(v?.trim() ?? '');
            if (n != null && n > 0) start(n.clamp(1, 720));
          },
        ),
      ],
      [
        MenuItem(
          '',
          l.sleepAfterTrack,
          checked: app.sleepAfterTrack,
          onTap: () {
            app.setSleepAfterTrack();
            showToast(l.toastSleepAfterTrack);
          },
        ),
      ],
      if (app.sleepOn)
        [
          MenuItem(
            '',
            left == null
                ? l.sleepOff
                : '${l.sleepOff} · ${l.sleepLeft(formatSleepLeft(left))}',
            onTap: () {
              app.setSleepTimer(null);
              showToast(l.toastSleepOff);
            },
          ),
        ],
    ],
  );
}
