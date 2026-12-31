import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/api.dart';
import '../core/app_state.dart';
import '../core/imp2_logic.dart';
import '../core/speech.dart';
import '../core/theme.dart';
import '../l10n/gen/app_localizations.dart';
import 'common.dart';
import 'media.dart';
import 'schedule.dart';

// ================================================================== worker feed: filter chips
/// One big (>= 48 dp) rounded chip: icon + short label. [selected] = a filter that is on.
/// [compact]: a 38 dp chip (smaller icon and text) that still has a 48 dp tap area around it (worker home filter row).
class BigChip extends StatelessWidget {
  const BigChip({super.key, required this.label, required this.icon, required this.onTap, this.selected = false, this.semantics, this.compact = false});
  final String label;
  final IconData icon;
  final VoidCallback onTap;
  final bool selected, compact;

  /// Screen-reader text when it should say more than the visible label.
  final String? semantics;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? BC.brandDark : BC.ink;
    void tap() {
      tapFeedback();
      onTap();
    }

    final chip = Material(
      color: selected ? BC.brandSoft : Colors.white,
      shape: StadiumBorder(side: BorderSide(color: selected ? BC.brand : BC.line, width: selected ? 2 : 1.2)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: tap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: compact ? 38 : 48, minWidth: 48),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 14),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: compact ? 18 : 20, color: fg),
              SizedBox(width: compact ? 5 : 6),
              Text(label, maxLines: 1, style: (compact ? context.tt.labelLarge! : context.tt.titleSmall!).copyWith(color: fg)),
            ]),
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      selected: selected,
      label: semantics ?? label,
      excludeSemantics: true,
      onTap: onTap,
      child: !compact
          ? chip
          // the visible chip is 38 dp; the transparent band around it keeps the tap area at 48 dp
          : GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: tap,
              child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 48), child: Center(widthFactor: 1, child: chip)),
            ),
    );
  }
}

String whenLabel(L l, FeedWhen w) => switch (w) { FeedWhen.any => l.i2WhenAny, FeedWhen.today => l.i2Today, FeedWhen.tomorrow => l.i2Tomorrow, FeedWhen.week => l.i2ThisWeek };

String sortLabel(L l, FeedSort s) => switch (s) { FeedSort.best => l.i2SortBest, FeedSort.nearest => l.i2SortNearest, FeedSort.pay => l.i2SortPay, FeedSort.newest => l.i2SortNewest };

IconData sortIcon(FeedSort s) => switch (s) {
      FeedSort.best => Icons.thumb_up_alt_rounded,
      FeedSort.nearest => Icons.near_me_rounded,
      FeedSort.pay => Icons.currency_rupee_rounded,
      FeedSort.newest => Icons.new_releases_rounded,
    };

/// A bottom sheet with big one-tap options; returns the tapped value (null = dismissed).
Future<T?> showChoiceSheet<T>(BuildContext context, {required String title, required List<(T, String, IconData)> options, required T current, String? speech, String lang = 'hi'}) {
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: Colors.white,
    builder: (c) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: c.tt.headlineSmall)),
            ReadButton(text: speech ?? title, lang: lang),
          ]),
          const SizedBox(height: 8),
          for (final (value, label, icon) in options)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _ChoiceTile(label: label, icon: icon, on: value == current, onTap: () => Navigator.pop(c, value)),
            ),
        ]),
      ),
    ),
  );
}

class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({required this.label, required this.icon, required this.on, required this.onTap});
  final String label;
  final IconData icon;
  final bool on;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: on,
        label: label,
        excludeSemantics: true,
        onTap: onTap,
        child: Material(
          color: on ? BC.brandSoft : BC.bg,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(BC.r), side: BorderSide(color: on ? BC.brand : BC.line, width: on ? 2 : 1)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () {
              tapFeedback();
              onTap();
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(children: [
                  Icon(icon, color: on ? BC.brandDark : BC.inkSoft),
                  const SizedBox(width: 12),
                  Expanded(child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.tt.titleMedium)),
                  if (on) const Icon(Icons.check_circle_rounded, color: BC.brand),
                ]),
              ),
            ),
          ),
        ),
      );
}

/// The row of chips under the jobs header: Near me · Urgent only · When · (trade) · Sort · (Clear).
class FeedFilterBar extends StatelessWidget {
  const FeedFilterBar(
      {super.key, required this.filters, required this.onChanged, required this.trades, this.lang = 'hi', this.compact = false, this.needsLocation = false, this.onNeedLocation});
  final FeedFilters filters;

  /// The feed does not know how far the jobs are (the worker's location is unknown): "Near me" first asks for the
  /// location through [onNeedLocation] (true = known now) instead of silently filtering nothing.
  final bool needsLocation;
  final Future<bool> Function()? onNeedLocation;

  /// Worker home: 38 dp chips (48 dp tap areas) and a soft fade on the right edge, so a chip cut by the screen edge
  /// reads as "scroll for more", not as a broken label.
  final bool compact;
  final ValueChanged<FeedFilters> onChanged;

  /// The worker's own skills; the trade chip only appears with two or more.
  final List<String> trades;
  final String lang;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final f = filters;
    final km = f.maxKm;
    // not a lazy ListView: every chip exists (tests, screen readers) and the row grows with large fonts
    final row = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: EdgeInsets.fromLTRB(2, 0, compact ? 28 : 2, 0),
      child: Row(
        children: [
          BigChip(
            compact: compact,
            key: const ValueKey('chipNear'),
            label: km == null ? l.i2NearMe : l.i2WithinKm(km.round()),
            icon: Icons.near_me_rounded,
            selected: km != null,
            onTap: () async {
              if (needsLocation && km == null && onNeedLocation != null) {
                if (!await onNeedLocation!()) return; // no location: the chip stays off
                if (!context.mounted) return;
              }
              final v = await showChoiceSheet<double>(context,
                  title: l.i2SheetDistance,
                  lang: lang,
                  current: km ?? -1,
                  options: [(-1.0, l.i2AnyDistance, Icons.public_rounded), for (final d in FeedFilters.distances) (d, l.i2WithinKm(d.round()), Icons.near_me_rounded)]);
              if (v != null) onChanged(f.withKm(v < 0 ? null : v));
            },
          ),
          const SizedBox(width: 8),
          BigChip(
            compact: compact,
            key: const ValueKey('chipUrgent'),
            label: l.i2UrgentOnly,
            icon: Icons.bolt_rounded,
            selected: f.urgentOnly,
            onTap: () => onChanged(f.withUrgent(!f.urgentOnly)),
          ),
          const SizedBox(width: 8),
          BigChip(
            compact: compact,
            key: const ValueKey('chipWhen'),
            label: f.when == FeedWhen.any ? l.i2WhenChip : whenLabel(l, f.when),
            icon: Icons.event_rounded,
            selected: f.when != FeedWhen.any,
            onTap: () async {
              final v = await showChoiceSheet<FeedWhen>(context,
                  title: l.i2SheetWhen,
                  lang: lang,
                  current: f.when,
                  options: [for (final w in FeedWhen.values) (w, whenLabel(l, w), w == FeedWhen.any ? Icons.all_inclusive_rounded : Icons.event_rounded)]);
              if (v != null) onChanged(f.withWhen(v));
            },
          ),
          if (trades.length > 1) ...[
            const SizedBox(width: 8),
            BigChip(
              compact: compact,
              key: const ValueKey('chipTrade'),
              label: f.trade == null ? l.i2AllTrades : tradeLabel(l, f.trade!),
              icon: f.trade == null ? Icons.handyman_rounded : TradeStyle.of(f.trade!).icon,
              selected: f.trade != null,
              onTap: () async {
                final v = await showChoiceSheet<String>(context,
                    title: l.i2SheetTrade,
                    lang: lang,
                    current: f.trade ?? '',
                    options: [('', l.i2AllTrades, Icons.handyman_rounded), for (final t in trades) (t, tradeLabel(l, t), TradeStyle.of(t).icon)]);
                if (v != null) onChanged(f.withTrade(v.isEmpty ? null : v));
              },
            ),
          ],
          const SizedBox(width: 8),
          BigChip(
            compact: compact,
            key: const ValueKey('chipSort'),
            label: sortLabel(l, f.sort),
            icon: sortIcon(f.sort),
            semantics: '${l.i2SheetSort}: ${sortLabel(l, f.sort)}',
            onTap: () async {
              final v = await showChoiceSheet<FeedSort>(context,
                  title: l.i2SheetSort, lang: lang, current: f.sort, options: [for (final s in FeedSort.values) (s, sortLabel(l, s), sortIcon(s))]);
              if (v != null) onChanged(f.withSort(v));
            },
          ),
          if (f.active) ...[
            const SizedBox(width: 8),
            BigChip(compact: compact, key: const ValueKey('chipClear'), label: l.i2ClearFilters, icon: Icons.filter_alt_off_rounded, onTap: () => onChanged(f.cleared())),
          ],
        ],
      ),
    );
    if (!compact) return row;
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (r) => const LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [Colors.white, Colors.white, Colors.transparent],
        stops: [0, 0.9, 1],
      ).createShader(r),
      child: row,
    );
  }
}

// ================================================================== hide / save
/// "Why not?" sheet. Returns the reason (`too_far` | `low_pay` | `not_my_work`), `''` for "just hide it", null when dismissed.
Future<String?> askHideReason(BuildContext context, {String lang = 'hi'}) {
  final l = L.of(context);
  return showChoiceSheet<String>(context,
      title: l.i2HideWhy,
      lang: lang,
      speech: '${l.i2HideWhy}. ${l.i2ReasonTooFar}. ${l.i2ReasonLowPay}. ${l.i2ReasonNotMine}',
      current: '~',
      options: [
        ('too_far', l.i2ReasonTooFar, Icons.near_me_disabled_rounded),
        ('low_pay', l.i2ReasonLowPay, Icons.money_off_rounded),
        ('not_my_work', l.i2ReasonNotMine, Icons.work_off_rounded),
        ('', l.i2ReasonNone, Icons.visibility_off_rounded),
      ]);
}

/// Hides [jobId] (after asking why, unless [reason] is given) and offers Undo. Returns true when hidden.
Future<bool> hideJobWithUndo(BuildContext context, AppState state, String jobId, {String? reason, bool ask = true}) async {
  final l = L.of(context);
  final messenger = ScaffoldMessenger.of(context);
  var why = reason;
  if (ask) {
    final pick = await askHideReason(context, lang: state.language ?? 'hi');
    if (pick == null) return false;
    why = pick.isEmpty ? null : pick;
  }
  try {
    await state.api.hideJob(jobId, reason: why);
  } catch (e) {
    if (context.mounted) showError(context, e);
    return false;
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      key: const ValueKey('hiddenSnack'),
      backgroundColor: BC.ink,
      duration: const Duration(seconds: 6),
      content: Text(l.i2JobHidden, style: const TextStyle(fontSize: 15, color: Colors.white)),
      action: SnackBarAction(
        label: l.i2Undo,
        textColor: BC.pending,
        onPressed: () => state.api.unhideJob(jobId).catchError((Object _) {}),
      ),
    ));
  return true;
}

/// Bookmarks / un-bookmarks a job with a short confirmation. Returns the new saved state (unchanged on error).
Future<bool> toggleSaveJob(BuildContext context, AppState state, String jobId, {required bool saved}) async {
  final l = L.of(context);
  final messenger = ScaffoldMessenger.of(context);
  try {
    if (saved) {
      await state.api.unsaveJob(jobId);
    } else {
      await state.api.saveJob(jobId);
    }
  } catch (e) {
    if (context.mounted) showError(context, e);
    return saved;
  }
  if (!saved) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        backgroundColor: BC.ink,
        duration: const Duration(seconds: 3),
        content: Text(l.i2JobSaved, style: const TextStyle(fontSize: 15, color: Colors.white)),
      ));
  }
  return !saved;
}

/// "Save for later" + "Not interested" under a job card's main button (two buttons side by side; stacked with a big system font).
class JobMarkActions extends StatelessWidget {
  const JobMarkActions({super.key, required this.saved, required this.onSave, required this.onHide});
  final bool saved;
  final VoidCallback onSave;
  final VoidCallback? onHide;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final save = _MarkButton(
      key: const ValueKey('markSave'),
      icon: saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
      label: saved ? l.i2RemoveSaved : l.i2SaveLater,
      color: saved ? BC.brandDark : kInkMuted,
      onTap: onSave,
    );
    final hide = onHide == null
        ? null
        : _MarkButton(key: const ValueKey('markHide'), icon: Icons.visibility_off_outlined, label: l.i2NotInterested, color: kInkMuted, onTap: onHide!);
    if (hide == null) return save;
    if (bigText(context)) return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [save, hide]);
    return Row(children: [Expanded(child: save), const SizedBox(width: 4), Expanded(child: hide)]);
  }
}

class _MarkButton extends StatelessWidget {
  const _MarkButton({super.key, required this.icon, required this.label, required this.color, required this.onTap});
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => TextButton(
        onPressed: () {
          tapFeedback();
          onTap();
        },
        style: TextButton.styleFrom(foregroundColor: color, minimumSize: const Size(48, 48), padding: const EdgeInsets.symmetric(horizontal: 8)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          ExcludeSemantics(child: Icon(icon, size: 20)),
          const SizedBox(width: 6),
          Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1, softWrap: false, style: context.tt.labelLarge!.copyWith(color: color)))),
        ]),
      );
}

// ================================================================== earnings insights
String monthTitle(BuildContext context, String yyyyMm) {
  final d = DateTime.tryParse('$yyyyMm-01');
  if (d == null) return yyyyMm;
  try {
    return DateFormat.yMMMM(Localizations.localeOf(context).toString()).format(d);
  } catch (_) {
    return DateFormat.yMMMM('en').format(d);
  }
}

/// Earnings tab: last 8 weeks as bars, this week vs last, average per day worked, best trade / locality, and the work history by month.
/// Loads by itself and fails quietly (the main earnings figures above never depend on it).
class EarningsInsightsSection extends StatefulWidget {
  const EarningsInsightsSection({super.key, required this.state, this.refresh});
  final AppState state;
  final Listenable? refresh;
  @override
  State<EarningsInsightsSection> createState() => _EarningsInsightsSectionState();
}

class _EarningsInsightsSectionState extends State<EarningsInsightsSection> {
  Json? _d;
  bool _loading = false, _failed = false;
  int _shown = 12;

  @override
  void initState() {
    super.initState();
    widget.refresh?.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    widget.refresh?.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final d = await widget.state.api.earningsInsights();
      if (mounted) setState(() => _d = d);
    } catch (_) {
      if (mounted && _d == null) setState(() => _failed = true); // keeps the old numbers, or shows nothing
    }
    _loading = false;
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final lang = widget.state.language ?? 'hi';
    final d = _d;
    if (d == null && _failed) return const SizedBox.shrink();
    if (d == null) {
      return const Padding(padding: EdgeInsets.only(bottom: 16), child: SizedBox(height: 96, child: DecoratedBox(decoration: BoxDecoration(color: BC.closedSoft, borderRadius: BorderRadius.all(Radius.circular(BC.rMd))))));
    }
    final weeks = (d['weeks'] as List).cast<Json>();
    final history = (d['history'] as List).cast<Json>();
    final thisW = (d['this_week_inr'] as num), lastW = (d['last_week_inr'] as num);
    final avg = (d['avg_per_day_inr'] as num), daysWorked = (d['days_worked'] as num).toInt();
    final empty = (d['total_8w_inr'] as num) <= 0 && history.isEmpty;
    final speech = l.i2InsightsSpeech(inr(thisW), inr(lastW), inr(avg));
    final bestTrade = d['best_trade'] as Map?, bestPlace = d['best_locality'] as Map?;
    final pct = (d['change_pct'] as num?)?.toInt();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionHeader(l.i2InsightsTitle, trailing: empty ? null : ReadButton(text: speech, lang: lang)),
      if (empty)
        InfoBanner(icon: Icons.insights_rounded, color: BC.info, text: l.i2InsightsEmpty)
      else ...[
        AppCard(
          padding: const EdgeInsets.all(BC.pad),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l.i2ThisWeek, style: BC.subtle),
            Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              Expanded(child: MoneyText(thisW, size: MoneySize.xl)),
              if (pct != null) ...[const SizedBox(width: 8), _ChangeChip(pct: pct)],
            ]),
            const SizedBox(height: 2),
            Text(l.i2LastWeek(inr(lastW)), style: BC.subtle),
            const SizedBox(height: 14),
            WeekBars(weeks: weeks),
            const SizedBox(height: 6),
            Text(l.i2Last8, style: BC.caption.copyWith(color: kInkMuted)),
          ]),
        ),
        const SizedBox(height: 10),
        AppCard(
          padding: const EdgeInsets.symmetric(horizontal: BC.pad, vertical: 6),
          child: Column(children: [
            _InsightRow(icon: Icons.today_rounded, color: BC.money, label: l.i2AvgPerDay, value: inr(avg), sub: l.i2DaysWorked(daysWorked)),
            if (bestTrade != null) ...[
              const Divider(height: 1),
              _InsightRow(
                  icon: TradeStyle.of(bestTrade['code'] as String).icon,
                  color: TradeStyle.of(bestTrade['code'] as String).color,
                  label: l.i2BestTrade,
                  value: tradeLabel(l, bestTrade['code'] as String),
                  sub: inr(bestTrade['total_inr'] as num)),
            ],
            if (bestPlace != null) ...[
              const Divider(height: 1),
              _InsightRow(icon: Icons.place_rounded, color: BC.info, label: l.i2BestPlace, value: '${bestPlace['name']}', sub: inr(bestPlace['total_inr'] as num)),
            ],
          ]),
        ),
      ],
      if (history.isNotEmpty) ...[
        SectionHeader(l.i2WorkHistory, padding: const EdgeInsets.fromLTRB(2, 20, 2, 8)),
        ..._historyRows(context, l, lang, history),
        if (history.length > _shown)
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 6),
            child: SecondaryButton(key: const ValueKey('historyMore'), label: l.i2ShowMore, icon: Icons.expand_more_rounded, onPressed: () => setState(() => _shown += 12)),
          ),
      ],
    ]);
  }

  List<Widget> _historyRows(BuildContext context, L l, String lang, List<Json> history) {
    final out = <Widget>[];
    final visible = history.take(_shown).toList();
    for (final (month, rows) in groupByMonth(visible)) {
      final total = rows.fold<num>(0, (s, r) => s + (r['amount_inr'] as num));
      out.add(Padding(
        padding: const EdgeInsets.fromLTRB(2, 8, 2, 8),
        child: Row(children: [
          Expanded(child: Text(monthTitle(context, month), maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.titleSmall!.copyWith(color: BC.inkSoft))),
          Text(inr(total), style: context.tt.titleSmall!.copyWith(color: BC.inkSoft, fontFeatures: BC.tabular)),
        ]),
      ));
      for (final r in rows) {
        out.add(Padding(padding: const EdgeInsets.only(bottom: 8), child: WorkHistoryRow(row: r, lang: lang)));
      }
    }
    return out;
  }
}

class _ChangeChip extends StatelessWidget {
  const _ChangeChip({required this.pct});
  final int pct;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final up = pct > 0, flat = pct == 0;
    final (fg, bg, icon) = flat ? (BC.closed, BC.closedSoft, Icons.trending_flat_rounded) : (up ? (BC.money, BC.moneySoft, Icons.trending_up_rounded) : (BC.pendingInk, BC.pendingSoft, Icons.trending_down_rounded));
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 150),
      child: StatusPill(label: flat ? l.i2SameAsLast : (up ? l.i2UpPct(pct) : l.i2DownPct(-pct)), color: fg, bg: bg, icon: icon),
    );
  }
}

class _InsightRow extends StatelessWidget {
  const _InsightRow({required this.icon, required this.color, required this.label, required this.value, required this.sub});
  final IconData icon;
  final Color color;
  final String label, value, sub;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(children: [
          ExcludeSemantics(child: IconBadge(icon, color: color, size: 40)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, style: BC.subtle),
              Text(value, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.tt.titleMedium!.copyWith(fontFeatures: BC.tabular)),
            ]),
          ),
          const SizedBox(width: 8),
          Flexible(child: Text(sub, maxLines: 2, textAlign: TextAlign.end, overflow: TextOverflow.ellipsis, style: BC.subtle.copyWith(fontFeatures: BC.tabular))),
        ]),
      );
}

/// Eight bars, oldest to newest, drawn with plain Containers (no chart package). The newest week is the strong colour.
/// The chart is one screen-reader item that lists the weeks; the bars themselves are not tappable.
class WeekBars extends StatelessWidget {
  const WeekBars({super.key, required this.weeks, this.height = 110});
  final List<Json> weeks;
  final double height;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final totals = [for (final w in weeks) w['total_inr'] as num];
    final fr = barFractions(totals);
    final label = [for (final w in weeks) '${weekLabel(w['start'] as String)}: ${inr(w['total_inr'] as num)}'].join(', ');
    return Semantics(
      label: '${l.i2Last8}. $label',
      image: true,
      child: ExcludeSemantics(
        child: SizedBox(
          height: height + 22,
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (var i = 0; i < weeks.length; i++)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                    Container(
                      key: ValueKey('bar$i'),
                      height: totals[i] <= 0 ? 3 : height * fr[i],
                      decoration: BoxDecoration(
                        color: totals[i] <= 0 ? BC.line : (i == weeks.length - 1 ? BC.brand : const Color(0xFFE9A47A)),
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
                      ),
                    ),
                    const SizedBox(height: 4),
                    SizedBox(height: 18, child: FittedBox(fit: BoxFit.scaleDown, child: Text(weekLabel(weeks[i]['start'] as String), maxLines: 1, style: BC.caption.copyWith(fontSize: 11, color: kInkMuted)))),
                  ]),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

/// One finished, paid job: customer, date, place, amount and the rating the customer gave. Tap to hear it.
class WorkHistoryRow extends StatelessWidget {
  const WorkHistoryRow({super.key, required this.row, required this.lang});
  final Json row;
  final String lang;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final trades = ((row['trades'] as List?) ?? const []).cast<String>();
    final first = trades.isEmpty ? '' : trades.first;
    final date = humanDate(l, row['date'] as String?) ?? '';
    final amount = row['amount_inr'] as num;
    final rating = row['rating'] as num?;
    final who = (row['customer_name'] as String?)?.isNotEmpty == true ? row['customer_name'] as String : l.i2Customer;
    final where = '${trades.map((t) => tradeLabel(l, t)).join(', ')}${row['locality'] == null ? '' : ' · ${row['locality']}'}';
    final speech = l.i2HistorySpeech(who, date, inr(amount));
    return AppCard(
      onTap: () => AudioFocus.instance.speak(speakable(speech, lang), lang, owner: 'row:$speech', toggle: true),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Semantics(
        label: '$who. $date. ${inr(amount)}. $where',
        excludeSemantics: true,
        child: Row(children: [
          IconBadge(TradeStyle.of(first).icon, color: TradeStyle.of(first).color, size: 44),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(who, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.titleMedium),
              Text('$date${where.isEmpty ? '' : ' · $where'}', maxLines: 2, overflow: TextOverflow.ellipsis, style: BC.subtle),
            ]),
          ),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
            ConstrainedBox(constraints: const BoxConstraints(maxWidth: 96), child: MoneyText(amount, size: MoneySize.m, color: BC.money, alignment: AlignmentDirectional.centerEnd)),
            if (rating != null) StarBadge(rating),
          ]),
        ]),
      ),
    );
  }
}
