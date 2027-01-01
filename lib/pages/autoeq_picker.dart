// AutoEQ profile picker dialog: fetches INDEX.md only when opened.
import 'package:flutter/widgets.dart';

import '../l10n/l10n.dart';
import '../music/autoeq.dart';
import '../state.dart';
import '../theme.dart';
import '../ui.dart';

void showAutoEqPicker(BuildContext context) {
  showDialogCard(
    context,
    title: context.l10n.autoEqChoose,
    width: 560,
    body: (close) => _AutoEqPicker(close: close),
  );
}

class _AutoEqPicker extends StatefulWidget {
  const _AutoEqPicker({required this.close});
  final VoidCallback close;

  @override
  State<_AutoEqPicker> createState() => _AutoEqPickerState();
}

class _AutoEqPickerState extends State<_AutoEqPicker> {
  final _query = TextEditingController();
  final _focus = FocusNode();
  List<AutoEqProfile>? _profiles;
  bool _failed = false;
  bool _loading = true;
  AutoEqProfile? _applying;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final list = await fetchAutoEqIndex();
    if (!mounted) return;
    setState(() {
      _loading = false;
      _failed = list.isEmpty;
      _profiles = list;
    });
    if (list.isEmpty) showToast(context.l10n.autoEqFetchFailed);
  }

  @override
  void dispose() {
    _query.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _apply(AutoEqProfile profile) async {
    if (_applying != null) return;
    setState(() => _applying = profile);
    final ok = await context.appRead.applyAutoEqProfile(profile);
    if (!mounted) return;
    setState(() => _applying = null);
    if (ok) widget.close();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    if (_loading) {
      return SizedBox(
        height: 120,
        child: Center(child: tx(l.stateLoading, 14, c: P.muted)),
      );
    }
    if (_failed) {
      return SizedBox(
        height: 120,
        child: Center(
          child: tx(l.autoEqFetchFailed, 14, w: w600, c: P.muted),
        ),
      );
    }
    final q = _query.text.trim().toLowerCase();
    final all = _profiles ?? const <AutoEqProfile>[];
    final filtered = q.isEmpty
        ? all
        : [
            for (final p in all)
              if (p.name.toLowerCase().contains(q) ||
                  p.source.toLowerCase().contains(q))
                p,
          ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: squircle(22, color: P.raised),
          alignment: Alignment.centerLeft,
          child: InputBox(
            controller: _query,
            focusNode: _focus,
            placeholder: l.autoEqSearchPlaceholder,
            autofocus: true,
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: 8),
        tx(l.autoEqNote, 11, w: w500, c: P.faint, lines: 2),
        const SizedBox(height: 10),
        SizedBox(
          height: 360,
          child: filtered.isEmpty
              ? Center(child: tx(l.commandPaletteNoResults, 14, c: P.muted))
              : ListView.builder(
                  itemCount: filtered.length,
                  itemBuilder: (_, i) {
                    final p = filtered[i];
                    final busy = identical(_applying, p);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Tap(
                        key: ValueKey('autoeq-profile-${p.name}'),
                        onTap: _applying == null ? () => _apply(p) : null,
                        builder: (_, h, _) => AnimatedContainer(
                          duration: fast,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: squircle(
                            12,
                            color: h ? P.hover : P.surface,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    tx(p.name, 14, w: w700),
                                    if (p.source.isNotEmpty) ...[
                                      const SizedBox(height: 2),
                                      tx(p.source, 12, w: w500, c: P.muted),
                                    ],
                                  ],
                                ),
                              ),
                              if (busy) tx(l.stateLoading, 12, c: P.muted),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
