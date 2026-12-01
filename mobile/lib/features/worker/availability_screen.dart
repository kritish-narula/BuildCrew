import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/feat2_logic.dart';
import '../../core/imp2_logic.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/feat2_widgets.dart';

/// Worker Profile -> "My availability": the next 14 days as a calendar. Tap a day to cycle
/// available -> half day (morning) -> half day (evening) -> busy. Customers see "Free tomorrow" on the worker's card,
/// can filter Browse workers by a date, and a hire books its day automatically (blue, can't be changed).
class AvailabilityScreen extends StatefulWidget {
  const AvailabilityScreen({super.key, required this.state});
  final AppState state;
  @override
  State<AvailabilityScreen> createState() => _AvailabilityScreenState();
}

class _AvailabilityScreenState extends State<AvailabilityScreen> {
  List<Json>? _days;
  bool _online = false;
  Object? _error;
  bool _saving = false;

  Api get _api => widget.state.api;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _apply(Json r) {
    _days = ((r['days'] as List).cast<Map>()).map((e) => e.cast<String, dynamic>()).toList();
    _online = r['online'] == true;
  }

  Future<void> _load() async {
    try {
      final r = await _api.myAvailability();
      if (mounted) {
        setState(() {
          _apply(r);
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// Optimistic: the cells change at once; a refusal puts the server's truth back.
  Future<void> _change(List<Json> changes) async {
    if (changes.isEmpty || _saving) return;
    HapticFeedback.selectionClick();
    final before = _days!;
    setState(() {
      _saving = true;
      _days = [
        for (final d in before)
          () {
            final c = changes.where((x) => x['day'] == d['day']).firstOrNull;
            return c == null ? d : {...d, 'state': c['state'], 'source': 'manual', 'default': false};
          }()
      ];
    });
    try {
      final r = await _api.setAvailability(changes);
      if (mounted) setState(() => _apply(r));
    } catch (e) {
      if (mounted) {
        setState(() => _days = before);
        showFeat2Error(context, e);
        _load();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  (String, Color, Color, Color) _look(L l, Json d) {
    if (d['source'] == 'job') return (l.f2AvailJobShort, BC.info, BC.infoSoft, BC.info);
    return switch (d['state'] as String) {
      'available' => (l.f2AvailFreeShort, BC.money, BC.moneySoft, BC.money),
      'half_am' => (l.f2AvailAmShort, BC.pendingInk, BC.pendingSoft, BC.pending),
      'half_pm' => (l.f2AvailPmShort, BC.pendingInk, BC.pendingSoft, BC.pending),
      _ => (l.f2AvailBusyShort, BC.closed, BC.closedSoft, kInkMuted),
    };
  }

  Widget _cell(L l, Json d, DateTime today) {
    final day = parseDay(d['day'] as String);
    final (label, fg, bg, edge) = _look(l, d);
    final isToday = day == today;
    final booked = d['source'] == 'job';
    return Semantics(
      button: !booked,
      label: '${DateFormat('EEE d MMM').format(day)}: $label',
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(BC.rSm), side: BorderSide(color: isToday ? BC.brand : edge.withValues(alpha: 0.5), width: isToday ? 2.2 : 1)),
        child: InkWell(
          key: ValueKey('day${d['day']}'),
          borderRadius: BorderRadius.circular(BC.rSm),
          onTap: () {
            if (booked) {
              showFeat2Error(context, ApiException('err.day_booked', ''));
            } else {
              _change([{'day': d['day'], 'state': nextAvailState(d['state'] as String)}]);
            }
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
            child: Column(mainAxisSize: MainAxisSize.min, mainAxisAlignment: MainAxisAlignment.center, children: [
              FittedBox(fit: BoxFit.scaleDown, child: Text('${day.day}', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: fg, fontFeatures: BC.tabular))),
              const SizedBox(height: 2),
              FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fg))),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _legend(String text, Color bg, Color edge) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 14, height: 14, decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(4), border: Border.all(color: edge))),
        const SizedBox(width: 6),
        Flexible(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: BC.caption)),
      ]);

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final days = _days;
    return Scaffold(
      appBar: AppBar(title: Text(l.f2AvailTitle)),
      body: days == null
          ? (_error != null ? Center(child: OutlinedButton(onPressed: _load, child: Text(l.retry))) : const SkeletonList(count: 3, itemHeight: 120))
          : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
              Text(l.f2AvailIntro, style: context.tt.bodyLarge),
              const SizedBox(height: 14),
              _quick(l, days),
              const SizedBox(height: 16),
              AppCard(padding: const EdgeInsets.all(12), child: _grid(l, days)),
              const SizedBox(height: 12),
              Wrap(spacing: 14, runSpacing: 6, children: [
                _legend(l.f2AvailAvailable, BC.moneySoft, BC.money),
                _legend(l.f2AvailHalfAm, BC.pendingSoft, BC.pending),
                _legend(l.f2AvailHalfPm, BC.pendingSoft, BC.pending),
                _legend(l.f2AvailBusy, BC.closedSoft, kInkMuted),
                _legend(l.f2AvailBooked, BC.infoSoft, BC.info),
              ]),
              const SizedBox(height: 12),
              Text(l.f2AvailHint, style: BC.subtle),
              const SizedBox(height: 4),
              Text(l.f2AvailSundayNote, style: BC.subtle),
              const SizedBox(height: 4),
              Text(l.f2AvailBookedNote, style: BC.subtle),
              if (_online) ...[
                const SizedBox(height: 12),
                InfoBanner(icon: Icons.circle, color: BC.money, text: l.f2AvailOnlineNote),
              ],
            ]),
    );
  }

  Widget _quick(L l, List<Json> days) {
    final today = dateOnly(DateTime.now());
    return Wrap(spacing: 10, runSpacing: 10, children: [
      SecondaryButton(
        key: const ValueKey('freeWeek'),
        expand: false,
        compact: true,
        icon: Icons.event_available_rounded,
        label: l.f2AvailFreeWeek,
        onPressed: _saving ? null : () => _change(quickFreeWeek(days, today)),
      ),
      SecondaryButton(
        key: const ValueKey('busyTomorrow'),
        expand: false,
        compact: true,
        icon: Icons.event_busy_rounded,
        label: l.f2AvailBusyTomorrow,
        onPressed: _saving ? null : () => _change(quickBusyTomorrow(days, today)),
      ),
    ]);
  }

  /// Monday-first calendar: the 14 days sit under their weekday, leading/trailing cells are blank.
  Widget _grid(L l, List<Json> days) {
    final today = dateOnly(DateTime.now());
    final first = parseDay(days.first['day'] as String);
    final cells = <Json?>[for (var i = 1; i < first.weekday; i++) null, ...days];
    while (cells.length % 7 != 0) {
      cells.add(null);
    }
    final head = [for (var i = 0; i < 7; i++) DateFormat('EEE').format(DateTime(2024, 1, 1 + i))]; // 2024-01-01 is a Monday
    return Column(children: [
      Row(children: [
        for (final h in head)
          Expanded(child: Center(child: FittedBox(fit: BoxFit.scaleDown, child: Text(h.substring(0, h.length > 3 ? 3 : h.length), style: BC.caption)))),
      ]),
      const SizedBox(height: 6),
      for (var r = 0; r < cells.length ~/ 7; r++)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: IntrinsicHeight(
            child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (var c = 0; c < 7; c++)
                Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(left: c == 0 ? 0 : 3, right: c == 6 ? 0 : 3),
                    child: cells[r * 7 + c] == null ? const SizedBox(height: 52) : _cell(l, cells[r * 7 + c]!, today),
                  ),
                ),
            ]),
          ),
        ),
    ]);
  }
}
