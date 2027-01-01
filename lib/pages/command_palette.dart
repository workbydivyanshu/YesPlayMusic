// Keyboard-first command palette (Ctrl/Cmd+K overlay).
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../data.dart';
import '../l10n/l10n.dart';
import '../theme.dart';
import '../ui.dart';
import '../state.dart';

class _PaletteAction {
  _PaletteAction({
    required this.label,
    required this.icon,
    required this.run,
    this.subtitle = '',
  });
  final String label, subtitle, icon;
  final VoidCallback run;
}

class CommandPalette extends StatefulWidget {
  const CommandPalette({super.key});

  @override
  State<CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends State<CommandPalette> {
  final _controller = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  int _selected = 0;
  List<_PaletteAction> _items = const [];

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _controller.addListener(() => setState(() => _selected = 0));
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _controller.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  bool _onKey(KeyEvent e) {
    if (e is KeyUpEvent) return false;
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      if (_items.isNotEmpty) {
        setState(() => _selected = (_selected + 1) % _items.length);
        _scrollToSelected();
      }
      return true;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_items.isNotEmpty) {
        setState(() {
          _selected = (_selected - 1 + _items.length) % _items.length;
        });
        _scrollToSelected();
      }
      return true;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (_items.isNotEmpty) {
        _run(_items[_selected.clamp(0, _items.length - 1)]);
      }
      return true;
    }
    return false;
  }

  void _scrollToSelected() {
    if (!_scroll.hasClients) return;
    const step = 52.0;
    final top = _selected * step;
    final viewTop = _scroll.position.pixels;
    final viewBottom = viewTop + _scroll.position.viewportDimension;
    double? target;
    if (top < viewTop) {
      target = top;
    } else if (top + step > viewBottom) {
      target = top + step - _scroll.position.viewportDimension;
    }
    if (target == null) return;
    _scroll.jumpTo(
      target.clamp(0, _scroll.position.maxScrollExtent).toDouble(),
    );
  }

  void _run(_PaletteAction action) {
    context.appRead.closeCommandPalette();
    action.run();
  }

  List<_PaletteAction> _buildActions(AppState app, AppLocalizations l) {
    void go(String route) => app.go(route);
    final actions = <_PaletteAction>[
      _PaletteAction(
        label: l.tabSongs,
        icon: 'library',
        run: () => go('/library/songs'),
      ),
      _PaletteAction(
        label: l.tabLiked,
        icon: 'heart-filled',
        run: () => go('/library/liked'),
      ),
      _PaletteAction(
        label: l.tabAlbums,
        icon: 'library',
        run: () => go('/library/albums'),
      ),
      _PaletteAction(
        label: l.tabPlaylists,
        icon: 'queue',
        run: () => go('/library/playlists'),
      ),
      _PaletteAction(
        label: l.tabArtists,
        icon: 'user',
        run: () => go('/library/artists'),
      ),
      if (app.showLibraryFolders && app.effectiveSourceId == 'local')
        _PaletteAction(
          label: l.tabFolders,
          icon: 'folder',
          run: () => go('/library/folders'),
        ),
      _PaletteAction(label: l.navStats, icon: 'clock', run: () => go('/stats')),
      _PaletteAction(
        label: l.navSettings,
        icon: 'gear',
        run: () => go('/settings'),
      ),
      _PaletteAction(label: l.navSearch, icon: 'search', run: app.focusSearch),
      _PaletteAction(
        label: app.playing ? l.actionPause : l.actionPlay,
        icon: app.playing ? 'pause' : 'play',
        run: app.togglePlay,
      ),
      _PaletteAction(label: l.actionNext, icon: 'next', run: app.next),
      _PaletteAction(label: l.actionPrev, icon: 'previous', run: app.prev),
      _PaletteAction(
        label: l.commandPaletteToggleTheme,
        icon: 'eye',
        subtitle: app.theme == AppTheme.sageCream
            ? l.themeDefault
            : l.themeSageCream,
        run: () {
          app.setTheme(
            app.theme == AppTheme.sageCream
                ? AppTheme.defaultTheme
                : AppTheme.sageCream,
          );
          app.applyTheme();
        },
      ),
      _PaletteAction(
        label: l.commandPaletteFocusFilter,
        icon: 'search',
        run: app.focusSongsFilter,
      ),
    ];
    final raw = _controller.text.trim();
    final q = raw.toLowerCase();
    if (q.isEmpty) {
      _items = actions;
      return actions;
    }
    final matched = <_PaletteAction>[
      for (final a in actions)
        if (a.label.toLowerCase().contains(q) ||
            a.subtitle.toLowerCase().contains(q))
          a,
    ];
    final tracks = app.library?.tracks ?? const <Track>[];
    final matches = <_PaletteAction>[];
    for (final track in tracks) {
      final hay = '${track.title} ${track.artist} ${track.album}'.toLowerCase();
      if (!hay.contains(q)) continue;
      matches.add(
        _PaletteAction(
          label: track.title,
          subtitle: track.artist,
          icon: 'music',
          run: () => app.playTrack(track),
        ),
      );
      if (matches.length >= 8) break;
    }
    final out = [
      ...matched,
      ...matches,
      _PaletteAction(
        label: l.commandPaletteSearchFor(raw),
        icon: 'search',
        run: () => app.searchFor(raw),
      ),
    ];
    _items = out;
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final l = context.l10n;
    final items = _buildActions(app, l);
    final selected = items.isEmpty ? -1 : _selected.clamp(0, items.length - 1);
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
      },
      child: Actions(
        actions: {
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              context.appRead.closeCommandPalette();
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: Stack(
            key: const ValueKey('command-palette'),
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: app.closeCommandPalette,
                  child: ColoredBox(color: ba(0.5)),
                ),
              ),
              Align(
                alignment: const Alignment(0, -0.55),
                child: Container(
                  width: 560,
                  constraints: const BoxConstraints(maxHeight: 460),
                  padding: const EdgeInsets.all(12),
                  decoration: squircle(
                    24,
                    color: P.floating,
                    side: BorderSide(color: P.dark ? wa(0.08) : ba(0.08)),
                    shadows: [
                      BoxShadow(
                        color: ba(P.dark ? 0.5 : 0.2),
                        blurRadius: 40,
                        offset: const Offset(0, 16),
                      ),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(
                        height: 44,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        decoration: squircle(20, color: P.raised),
                        alignment: Alignment.centerLeft,
                        child: InputBox(
                          controller: _controller,
                          focusNode: _focus,
                          placeholder: l.commandPaletteHint,
                          autofocus: true,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Flexible(
                        child: items.isEmpty
                            ? Padding(
                                padding: const EdgeInsets.all(20),
                                child: Center(
                                  child: tx(
                                    l.commandPaletteNoResults,
                                    14,
                                    w: w600,
                                    c: P.muted,
                                  ),
                                ),
                              )
                            : ListView.builder(
                                controller: _scroll,
                                shrinkWrap: true,
                                itemCount: items.length,
                                itemExtent: 52,
                                itemBuilder: (_, i) {
                                  final item = items[i];
                                  final active = i == selected;
                                  return Tap(
                                    key: ValueKey('palette-item-$i'),
                                    onTap: () => _run(item),
                                    builder: (_, h, _) => AnimatedContainer(
                                      duration: fast,
                                      margin: const EdgeInsets.symmetric(
                                        vertical: 2,
                                      ),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                      ),
                                      decoration: squircle(
                                        12,
                                        color: active || h
                                            ? P.hover
                                            : P.surface,
                                      ),
                                      child: Row(
                                        children: [
                                          Ico(
                                            item.icon,
                                            size: 20,
                                            color: P.ink,
                                          ),
                                          const SizedBox(width: 12),
                                          Expanded(
                                            child: Column(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                tx(
                                                  item.label,
                                                  14,
                                                  w: w700,
                                                  lines: 1,
                                                ),
                                                if (item.subtitle.isNotEmpty)
                                                  tx(
                                                    item.subtitle,
                                                    12,
                                                    w: w500,
                                                    c: P.muted,
                                                    lines: 1,
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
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
  }
}
