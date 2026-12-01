import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/feat2_widgets.dart';
import '../../widgets/media.dart';
import '../../widgets/trust_widgets.dart';
import '../worker/worker_shell.dart' show initials;

/// Quotes side by side: 2-3 workers as columns, one row per fact (price, rating, jobs, distance, verified, availability,
/// warranty). The best value in each row is green. The fact labels stay put on the left; the workers scroll sideways, so
/// it fits a 320 dp phone. "Accept" returns the quote to the job page (`Navigator.pop(bid)`), which starts the hire.
class CompareQuotesScreen extends StatefulWidget {
  const CompareQuotesScreen({super.key, required this.bids});

  /// Open quotes of the job (`customerJob()['bids']`), already in the order the customer sees them.
  final List<Json> bids;
  @override
  State<CompareQuotesScreen> createState() => _CompareQuotesScreenState();
}

class _CompareQuotesScreenState extends State<CompareQuotesScreen> {
  static const _labelW = 92.0, _colW = 116.0;
  late final List<String> _picked = [for (final b in widget.bids.take(3)) b['id'] as String];

  Json _w(Json b) => b['worker'] as Json;
  List<Json> get _shown => [for (final id in _picked) widget.bids.firstWhere((b) => b['id'] == id)];

  void _toggle(String id) => setState(() {
        if (_picked.contains(id)) {
          if (_picked.length > 2) _picked.remove(id); // a comparison needs at least two
        } else if (_picked.length < 3) {
          _picked.add(id);
        }
      });

  /// Indexes (into [vals]) of the best value; empty when every value is equal or unknown.
  Set<int> _best(List<num?> vals, {required bool lowest}) {
    final known = [for (final v in vals) if (v != null) v];
    if (known.length < 2) return const {};
    final target = lowest ? known.reduce((a, b) => a < b ? a : b) : known.reduce((a, b) => a > b ? a : b);
    if (known.every((v) => v == target)) return const {};
    return {for (final (i, v) in vals.indexed) if (v == target) i};
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final shown = _shown;
    final double scale = MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.6).toDouble();
    final rowH = 56.0 * scale;
    final prices = [for (final b in shown) b['price_inr'] as num?];
    final ratings = [for (final b in shown) ((_w(b)['rating'] as num?) ?? 0) == 0 ? null : _w(b)['rating'] as num?];
    final jobs = [for (final b in shown) _w(b)['completed_jobs'] as num?];
    final kms = [for (final b in shown) b['distance_km'] as num?];
    final warranty = [for (final b in shown) ((b['warranty_days'] as num?) ?? 0) > 0 ? b['warranty_days'] as num? : null];
    final bestPrice = _best(prices, lowest: true), bestRating = _best(ratings, lowest: false), bestJobs = _best(jobs, lowest: false);
    final bestKm = _best(kms, lowest: true), bestWarranty = _best(warranty, lowest: false);

    Widget label(String t) => Container(
          height: rowH,
          width: _labelW,
          alignment: AlignmentDirectional.centerStart,
          padding: const EdgeInsetsDirectional.only(start: 12, end: 6),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: BC.line))),
          child: Text(t, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: BC.inkSoft, height: 1.2)),
        );

    Widget cell(Widget child, {bool best = false}) => Container(
          height: rowH,
          width: _colW,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          decoration: BoxDecoration(color: best ? BC.moneySoft : null, border: const Border(bottom: BorderSide(color: BC.line))),
          child: child,
        );

    Widget text(String t, {bool best = false}) => Text(t,
        maxLines: 2,
        textAlign: TextAlign.center,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 15, fontWeight: best ? FontWeight.w800 : FontWeight.w600, color: best ? BC.money : BC.ink, height: 1.2));

    final rows = <(String, List<Widget>)>[
      (l.imp1CmpPrice, [for (final (i, b) in shown.indexed) cell(MoneyText(b['price_inr'] as num, size: MoneySize.m), best: bestPrice.contains(i))]),
      (l.imp1CmpRating, [
        for (final (i, b) in shown.indexed)
          cell(
            ratings[i] == null
                ? text('—')
                : FittedBox(fit: BoxFit.scaleDown, child: StarBadge(_w(b)['rating'] as num, count: (_w(b)['rating_count'] as num?)?.toInt())),
            best: bestRating.contains(i),
          )
      ]),
      (l.imp1CmpJobs, [for (final (i, b) in shown.indexed) cell(text('${(_w(b)['completed_jobs'] as num?)?.toInt() ?? 0}', best: bestJobs.contains(i)), best: bestJobs.contains(i))]),
      (l.imp1CmpDistance, [
        for (final (i, b) in shown.indexed)
          cell(text(kms[i] == null ? '—' : l.cxKmAway(kms[i]!.toStringAsFixed(1)), best: bestKm.contains(i)), best: bestKm.contains(i))
      ]),
      (l.imp1CmpVerified, [
        for (final b in shown)
          cell(_w(b)['police_verified'] == true
              ? FittedBox(fit: BoxFit.scaleDown, child: Row(mainAxisSize: MainAxisSize.min, children: [const PoliceBadge(size: 18), const SizedBox(width: 4), Text(l.policeVerified, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700))]))
              : (_w(b)['verified'] == true
                  ? FittedBox(fit: BoxFit.scaleDown, child: Row(mainAxisSize: MainAxisSize.min, children: [const Icon(Icons.verified_rounded, color: BC.info, size: 18), const SizedBox(width: 4), Text(l.imp1CmpIdChecked, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700))]))
                  : text('—')))
      ]),
      (l.imp1CmpAvailability, [
        for (final b in shown)
          cell(b['schedule_flag'] != null
              ? text(b['schedule_flag'] == 'busy_on_day' ? l.f2BusyOnDay : l.f2HalfOnDay)
              : (b['can_come_today'] == true
                  ? text(l.cxCanComeToday, best: true)
                  : (AvailabilityChip.has(_w(b)['availability']) ? FittedBox(fit: BoxFit.scaleDown, child: AvailabilityChip(availability: _w(b)['availability'])) : text('—'))))
      ]),
      (l.imp1CmpWarranty, [
        for (final (i, b) in shown.indexed)
          cell(warranty[i] == null ? text('—') : text(l.warrantyChip((warranty[i]!).toInt()), best: bestWarranty.contains(i)), best: bestWarranty.contains(i))
      ]),
    ];

    final head = shown
        .map((b) => Container(
              width: _colW,
              height: 92 * scale,
              padding: const EdgeInsets.fromLTRB(6, 10, 6, 6),
              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: BC.line, width: 2)), color: b['best_match'] == true ? BC.moneySoft : null),
              child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                CircleAvatar(radius: 18, backgroundColor: BC.brand, child: Text(initials(_w(b)['name'] as String), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 13))),
                const SizedBox(height: 6),
                Text(_w(b)['name'] as String, maxLines: 2, textAlign: TextAlign.center, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w800, height: 1.15)),
              ]),
            ))
        .toList();

    return Scaffold(
      appBar: AppBar(title: Text(l.imp1Compare)),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(widget.bids.length > 3 ? l.imp1CmpPickHint : l.imp1CmpBestHint, style: BC.caption),
            if (widget.bids.length > 2) ...[
              const SizedBox(height: 6),
              Wrap(spacing: 8, runSpacing: 4, children: [
                for (final b in widget.bids)
                  FilterChip(
                    key: ValueKey('cmpPick${b['id']}'),
                    selected: _picked.contains(b['id']),
                    onSelected: (_) => _toggle(b['id'] as String),
                    label: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 190),
                      child: Text('${(_w(b)['name'] as String).split(' ').first} · ${inr(b['price_inr'] as num)}', maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
              ]),
            ],
          ]),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.only(bottom: 24),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Column(children: [
                Container(width: _labelW, height: 92 * scale, decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: BC.line, width: 2)))),
                for (final r in rows) label(r.$1),
                SizedBox(width: _labelW, height: 64 * scale),
              ]),
              Expanded(
                child: SingleChildScrollView(
                  key: const ValueKey('cmpTable'),
                  scrollDirection: Axis.horizontal,
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    for (final (i, b) in shown.indexed)
                      Column(children: [
                        head[i],
                        for (final r in rows) r.$2[i],
                        Container(
                          width: _colW,
                          height: 64 * scale,
                          alignment: Alignment.center,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: FilledButton(
                            key: ValueKey('cmpAccept${b['id']}'),
                            onPressed: b['status'] == 'pending' && b['expired'] != true ? () => Navigator.of(context).pop(b) : null,
                            style: FilledButton.styleFrom(minimumSize: const Size(0, 44), padding: const EdgeInsets.symmetric(horizontal: 10)),
                            child: BtnLabel(l.accept),
                          ),
                        ),
                      ]),
                  ]),
                ),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}
