import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/feat2_logic.dart' show dateOnly, dayKey;
import '../../core/theme.dart';
import '../../widgets/feat2_widgets.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import 'customer_home.dart' show customerRoute;
import '../../widgets/media.dart';
import '../../widgets/schedule.dart';
import '../worker/assignment_screen.dart' show EscrowLine;
import '../../widgets/trust_widgets.dart';
import '../worker/growth_ui.dart' show LevelCard;
import '../worker/worker_shell.dart' show badgeLabel, initials;
import 'post_job.dart' show hireAgain, trades;

/// "Browse workers nearby" — verified workers, best rated first, filter by trade.
class BrowseWorkersScreen extends StatefulWidget {
  const BrowseWorkersScreen({super.key, required this.state});
  final AppState state;
  @override
  State<BrowseWorkersScreen> createState() => _BrowseWorkersScreenState();
}

class _BrowseWorkersScreenState extends State<BrowseWorkersScreen> {
  String? _trade;
  DateTime? _freeOn; // "Free on <date>" filter

  Future<void> _pickDay() async {
    final today = dateOnly(DateTime.now());
    final d = await showDatePicker(context: context, initialDate: _freeOn ?? today.add(const Duration(days: 1)), firstDate: today, lastDate: today.add(const Duration(days: 13)));
    if (d != null && mounted) setState(() => _freeOn = dateOnly(d));
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.browseWorkers)),
      body: Column(children: [
        SizedBox(
          height: 56,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(selected: _trade == null, label: BtnLabel(l.all), onSelected: (_) => setState(() => _trade = null)),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: FilterChip(
                key: const ValueKey('freeOnFilter'),
                selected: _freeOn != null,
                avatar: const Icon(Icons.event_available_rounded, size: 18, color: BC.money),
                label: Text(_freeOn == null ? l.f2FreeOnFilter : l.f2FreeOnDate(DateFormat('EEE d MMM').format(_freeOn!))),
                onSelected: (on) => on ? _pickDay() : setState(() => _freeOn = null),
              ),
            ),
            for (final t in trades)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  selected: _trade == t,
                  avatar: Icon(TradeStyle.of(t).icon, size: 18, color: TradeStyle.of(t).color),
                  label: Text(tradeLabel(l, t)),
                  onSelected: (_) => setState(() => _trade = t),
                ),
              ),
          ]),
        ),
        Expanded(
          child: AsyncList<List<Json>>(
            key: ValueKey('$_trade|${_freeOn == null ? '' : dayKey(_freeOn!)}'),
            load: () => widget.state.api.browseWorkers(_trade, freeOn: _freeOn == null ? null : dayKey(_freeOn!)),
            builder: (ctx, ws, _) => ws.isEmpty
                ? ListView(children: [EmptyState(icon: Icons.groups_rounded, text: l.noWorkers)])
                : ListView.separated(
                    padding: const EdgeInsets.all(16),
                    itemCount: ws.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 10),
                    itemBuilder: (ctx, i) {
                      final w = ws[i];
                      return Card(
                        child: ListTile(
                          minTileHeight: 84,
                          onTap: () => Navigator.of(context).push(customerRoute<void>(
                              builder: (_) => WorkerProfileScreen(state: widget.state, workerId: w['id'] as String))),
                          leading: Stack(children: [
                            CircleAvatar(radius: 26, backgroundColor: BC.brand,
                                child: Text(initials(w['name'] as String), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700))),
                            if (w['online'] == true)
                              const Positioned(right: 0, bottom: 0, child: CircleAvatar(radius: 7, backgroundColor: Colors.white, child: CircleAvatar(radius: 5, backgroundColor: BC.money))),
                          ]),
                          title: Row(children: [
                            Flexible(child: Text(w['name'] as String, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17))),
                            if (w['police_verified'] == true) const Padding(padding: EdgeInsets.only(left: 4), child: PoliceBadge()),
                          ]),
                          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                            Text(
                                '${(w['trades'] as List).map((t) => tradeLabel(l, t as String)).join(', ')}${w['level'] != null && w['level'] != 'helper' ? ' · ${levelLabel(l, w['level'] as String)}' : ''}',
                                maxLines: 2, overflow: TextOverflow.ellipsis),
                            if (AvailabilityChip.has(w['availability'])) Padding(padding: const EdgeInsets.only(top: 4), child: AvailabilityChip(availability: w['availability'])),
                          ]),
                          trailing: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
                            StarBadge(w['rating'] as num),
                            Text(l.jobsDone(w['completed_jobs'] as int), style: const TextStyle(color: BC.inkSoft, fontSize: 13)),
                          ]),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ]),
    );
  }
}

class WorkerProfileScreen extends StatelessWidget {
  const WorkerProfileScreen({super.key, required this.state, required this.workerId});
  final AppState state;
  final String workerId;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Scaffold(
      appBar: AppBar(),
      body: AsyncList<Json>(
        load: () => state.api.workerPublic(workerId),
        builder: (ctx, w, _) {
          final b = w['breakdown'] as Json;
          final history = (w['history'] as List).cast<Json>();
          return ListView(padding: const EdgeInsets.fromLTRB(20, 0, 20, 32), children: [
            Row(children: [
              CircleAvatar(radius: 40, backgroundColor: BC.brand,
                  child: Text(initials(w['name'] as String), style: const TextStyle(color: Colors.white, fontSize: 28, fontWeight: FontWeight.w700))),
              const SizedBox(width: 16),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Flexible(child: Text(w['name'] as String, style: Theme.of(context).textTheme.headlineSmall)),
                    if (w['verified'] == true) const Padding(padding: EdgeInsets.only(left: 6), child: Icon(Icons.verified_rounded, color: BC.info)),
                  ]),
                  Wrap(spacing: 6, runSpacing: 6, children: [
                    for (final t in w['trades'] as List) TradeChip(t as String),
                    if (w['police_verified'] == true) const PoliceBadge(label: true),
                  ]),
                ]),
              ),
            ]),
            const SizedBox(height: 16),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(children: [
                  Row(children: [
                    StarBadge(b['overall'] as num, big: true),
                    const SizedBox(width: 8),
                    Text(l.ratingFromJobs(b['count'] as int), style: const TextStyle(color: BC.inkSoft, fontWeight: FontWeight.w600)),
                  ]),
                  const SizedBox(height: 6),
                  RatingBars(breakdown: b),
                ]),
              ),
            ),
            if (w['level_card'] is Map) ...[
              const SizedBox(height: 12),
              LevelCard(
                level: (w['level_card'] as Map).cast<String, dynamic>(),
                streak: (w['streak'] as Map?)?.cast<String, dynamic>(),
                record: (w['warranty_record'] as Map?)?.cast<String, dynamic>(),
              ),
            ],
            const SizedBox(height: 12),
            PrimaryButton(
              icon: Icons.replay_circle_filled_rounded,
              label: l.hireAgain,
              onPressed: () async {
                final posted = await hireAgain(context, state, workerId: workerId);
                if (posted == true && context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
              },
            ),
            for (final bd in (w['badges'] as List).cast<String>())
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: InfoBanner(icon: Icons.workspace_premium_rounded, color: const Color(0xFFB45309),
                    text: badgeLabel(l, bd, b['overall'] as num, b['count'] as int)),
              ),
            const SizedBox(height: 16),
            if (history.isNotEmpty) Text(l.workHistory, style: Theme.of(context).textTheme.titleLarge),
            for (final h in history)
              Card(
                margin: const EdgeInsets.only(top: 10),
                clipBehavior: Clip.antiAlias,
                child: Row(children: [
                  AppImage(h['photo'] as String?, width: 96, height: 96),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      StarBadge(h['rating'] as num),
                      Text('${h['locality']} · ${humanDate(l, h['date'] as String?) ?? ''}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: BC.inkSoft)),
                      if (h['comment'] != null) Text('“${h['comment']}”', style: const TextStyle(fontStyle: FontStyle.italic)),
                    ]),
                  ),
                ]),
              ),
          ]);
        },
      ),
    );
  }
}

/// C6 — receipts with escrow status.
class PaymentsScreen extends StatelessWidget {
  const PaymentsScreen({super.key, required this.state});
  final AppState state;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.payments)),
      body: AsyncList<List<Json>>(
        load: state.api.payments,
        builder: (ctx, ps, _) => ps.isEmpty
            ? ListView(children: [EmptyState(icon: Icons.receipt_long_rounded, text: l.noPaymentsYet)])
            : ListView.separated(
                padding: const EdgeInsets.all(16),
                itemCount: ps.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (ctx, i) {
                  final p = ps[i];
                  return Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          Expanded(
                            child: Text('${(p['trades'] as List).map((t) => tradeLabel(l, t as String)).join(', ')} · ${p['locality']}',
                                style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                          ),
                          const SizedBox(width: 8),
                          MoneyText(p['amount_inr'] as num, size: MoneySize.l, alignment: AlignmentDirectional.centerEnd),
                        ]),
                        if (p['worker_name'] != null) Text(p['worker_name'] as String, style: const TextStyle(color: BC.inkSoft)),
                        if (((p['warranty_days'] as num?) ?? 0) > 0) Padding(padding: const EdgeInsets.only(top: 6), child: WarrantyChip((p['warranty_days'] as num).toInt())),
                        Text(l.feeIncluded(inr(p['platform_fee_inr'] as num)), style: const TextStyle(color: BC.inkSoft, fontSize: 13)),
                        EscrowLine(state: p['escrow_state'] as String, amount: p['escrow_state'] == 'held' ? p['amount_inr'] as num : p['worker_payout_inr'] as num),
                        if (p['job_id'] != null && const ['held', 'released', 'split'].contains(p['escrow_state']))
                          Padding(
                            padding: const EdgeInsets.only(top: 10),
                            child: BillButton(state: state, jobId: p['job_id'] as String, assignmentId: p['job_kind'] == 'team' ? p['assignment_id'] as String? : null, compact: true),
                          ),
                      ]),
                    ),
                  );
                },
              ),
      ),
    );
  }
}
