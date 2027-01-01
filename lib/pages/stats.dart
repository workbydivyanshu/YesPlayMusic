// Listening stats + history: on-device only, derived from playlog.json.
import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import '../l10n/l10n.dart';
import '../playlog.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';
import 'common.dart';

String _eventTime(DateTime at) {
  try {
    return DateFormat(
      'yyyy-MM-dd HH:mm',
      currentLocale.toLanguageTag(),
    ).format(at);
  } catch (_) {
    return DateFormat('yyyy-MM-dd HH:mm', 'en_US').format(at);
  }
}

String _durationText(double seconds, AppLocalizations l) {
  if (seconds >= 3600) return l.durationHours((seconds / 3600).round());
  return l.durationMinutes((seconds / 60).round());
}

class StatsPage extends StatelessWidget {
  const StatsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final l = context.l10n;
    final events = app.playEvents;
    final topTracksList = topTracks(events);
    final topArtistsList = topArtists(events);
    final topAlbumsList = topAlbums(events);
    final days = last30DayPlays(events);
    final locale = Localizations.localeOf(context);

    final header = Row(
      children: [
        BackBtn(onTap: app.back),
        const SizedBox(width: 16),
        Expanded(
          child: tx(
            l.statsTitle,
            32,
            w: w900,
            f: F.wide,
            key: const ValueKey('stats-title'),
          ),
        ),
        if (events.isNotEmpty)
          Btn(
            key: const ValueKey('stats-clear-btn'),
            label: l.statsClear,
            icon: 'close',
            onTap: () async {
              final ok = await confirmAction(
                context,
                icon: 'clock',
                title: l.statsClearTitle,
                message: l.statsClearMessage,
                action: l.statsClear,
                danger: true,
              );
              if (ok) app.clearPlaylog();
            },
          ),
        const SizedBox(width: 8),
        Btn(
          key: const ValueKey('stats-history-btn'),
          label: l.statsHistory,
          icon: 'clock',
          kind: BtnKind.primary,
          onTap: () => app.go('/history'),
        ),
      ],
    );

    if (events.isEmpty) {
      return ScrollEdgeFade(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(40, 20, 40, 140),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              header,
              const SizedBox(height: 64),
              Center(child: EmptyMessage(title: l.statsEmpty)),
            ],
          ),
        ),
      );
    }

    final totalSec = totalListenedSeconds(events);
    return ScrollEdgeFade(
      child: SingleChildScrollView(
        key: const ValueKey('stats-page'),
        padding: const EdgeInsets.fromLTRB(40, 20, 40, 140),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            header,
            const SizedBox(height: 28),
            Row(
              children: [
                Expanded(
                  child: _SummaryCard(
                    key: const ValueKey('stats-total-plays'),
                    label: l.statsTotalPlays,
                    value: formatCount(events.length, locale),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: _SummaryCard(
                    key: const ValueKey('stats-total-time'),
                    label: l.statsTotalTime,
                    value: _durationText(totalSec, l),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 28),
            _StatsSection(
              title: l.statsLast30Days,
              child: SizedBox(
                height: 120,
                child: _DayBars(days: days),
              ),
            ),
            const SizedBox(height: 28),
            _StatsSection(
              title: l.statsTopTracks,
              child: _Ranking(
                items: topTracksList,
                playsLabel: l.statsPlaysCount,
                subtitle: (g) => g.subtitle,
                keyPrefix: 'stats-track',
              ),
            ),
            const SizedBox(height: 28),
            _StatsSection(
              title: l.statsTopArtists,
              child: _Ranking(
                items: topArtistsList,
                playsLabel: l.statsPlaysCount,
                subtitle: (_) => '',
                keyPrefix: 'stats-artist',
              ),
            ),
            const SizedBox(height: 28),
            _StatsSection(
              title: l.statsTopAlbums,
              child: _Ranking(
                items: topAlbumsList,
                playsLabel: l.statsPlaysCount,
                subtitle: (g) => g.subtitle,
                keyPrefix: 'stats-album',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({
    super.key,
    required this.label,
    required this.value,
  });
  final String label, value;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
    decoration: squircle(24, color: P.surface),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        tx(label, 13, w: w600, c: P.muted),
        const SizedBox(height: 6),
        tx(value, 30, w: w900, f: F.wide, tnum: true),
      ],
    ),
  );
}

class _StatsSection extends StatelessWidget {
  const _StatsSection({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(header: true, child: tx(title, 20, w: w700, f: F.semi)),
      const SizedBox(height: 10),
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: squircle(24, color: P.surface),
        child: child,
      ),
    ],
  );
}

class _DayBars extends StatelessWidget {
  const _DayBars({required this.days});
  final List<({DateTime day, int plays})> days;

  @override
  Widget build(BuildContext context) {
    var maxPlays = 0;
    for (final d in days) {
      if (d.plays > maxPlays) maxPlays = d.plays;
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        for (final (i, d) in days.indexed) ...[
          if (i > 0) const SizedBox(width: 3),
          Expanded(
            child: Container(
              key: ValueKey('stats-bar-$i'),
              height: maxPlays > 0 ? 12 + 88 * d.plays / maxPlays : 12,
              decoration: squircle(
                4,
                color: d.plays > 0 ? accent : P.raised,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _Ranking extends StatelessWidget {
  const _Ranking({
    required this.items,
    required this.playsLabel,
    required this.subtitle,
    required this.keyPrefix,
  });
  final List<PlayGroup> items;
  final String Function(int count) playsLabel;
  final String Function(PlayGroup) subtitle;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      children: [
        for (final (i, g) in items.indexed) ...[
          if (i > 0) Container(height: 1, color: P.line),
          Padding(
            key: ValueKey('$keyPrefix-$i'),
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Row(
              children: [
                SizedBox(
                  width: 32,
                  child: tx(
                    '${i + 1}',
                    14,
                    w: w700,
                    c: P.faint,
                    tnum: true,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      tx(g.title, 15, w: w700),
                      if (subtitle(g).isNotEmpty) ...[
                        const SizedBox(height: 2),
                        tx(subtitle(g), 13, w: w500, c: P.muted),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                tx(playsLabel(g.plays), 13, w: w600, c: P.faint, tnum: true),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.app;
    final l = context.l10n;
    final recent = recentEvents(app.playEvents, limit: 100);
    return ScrollEdgeFade(
      child: SingleChildScrollView(
        key: const ValueKey('history-page'),
        padding: const EdgeInsets.fromLTRB(40, 20, 40, 140),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                BackBtn(onTap: app.back),
                const SizedBox(width: 16),
                Expanded(
                  child: tx(
                    l.historyTitle,
                    32,
                    w: w900,
                    f: F.wide,
                    key: const ValueKey('history-title'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 28),
            if (recent.isEmpty)
              Center(child: EmptyMessage(title: l.historyEmpty))
            else
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                decoration: squircle(24, color: P.surface),
                child: Column(
                  children: [
                    for (final (i, e) in recent.indexed) ...[
                      if (i > 0) Container(height: 1, color: P.line),
                      Padding(
                        key: ValueKey('history-row-$i'),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 160,
                              child: tx(
                                _eventTime(
                                  DateTime.fromMillisecondsSinceEpoch(e.ts),
                                ),
                                13,
                                w: w500,
                                c: P.faint,
                                tnum: true,
                              ),
                            ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  tx(e.title, 15, w: w700),
                                  if (e.artist.isNotEmpty || e.album.isNotEmpty)
                                    tx(
                                      [
                                        e.artist,
                                        e.album,
                                      ].where((s) => s.isNotEmpty).join(' · '),
                                      13,
                                      w: w500,
                                      c: P.muted,
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            tx(
                              _durationText(e.listenedSec, l),
                              13,
                              w: w600,
                              c: P.faint,
                              tnum: true,
                            ),
                          ],
                        ),
                      ),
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
