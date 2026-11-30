import 'dart:async';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/theme.dart';
import '../l10n/gen/app_localizations.dart';
import 'common.dart';
import 'fair_price.dart' show inrRange;
import 'media.dart' show inr;

/// Widgets of the "instant price estimate", "urgent jobs" and "customer reliability" features.
/// JSON they read (backend + DemoApi):
///  * `/customer/price-estimate`: `items[{trade, low_inr, high_inr}]`, `total_low_inr`, `total_high_inr`, `city`, `urgent_fee_inr`
///  * job card: `urgent`, `urgent_until`, `urgent_lapsed`, `urgent_fee_inr`; quote: `expires_at`, `expired`
///  * worker feed / job detail: `customer_summary` {name, rating, rating_count, jobs_completed, cancelled_recent, recent_total,
///    pay (on_time|late|null), disputes, is_new, risk (cancelled|disputes|late_pay|null)}

// ------------------------------------------------------------------ helpers
/// "1:58:12" above one hour, "28:05" below.
String countdownText(Duration d) {
  final s = d.inSeconds < 0 ? 0 : d.inSeconds;
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

/// What goes to the estimator for one work item: the customer's text plus the job template's unit hint
/// (e.g. "Wall painting (1 room)" -> "350 sq ft") unless the customer wrote a quantity of their own. The '|' separator of
/// the API is never part of the text.
String estimateText(String text, {String? hint}) {
  final t = text.replaceAll('|', ' ').trim();
  if (hint == null || hint.isEmpty) return t;
  if (RegExp(r'\d').hasMatch(t) && !t.contains(hint)) return t; // the customer gave their own numbers
  return '$t $hint'.trim();
}

/// Rebuilds every second while mounted (countdowns). Stops by itself on dispose.
class _Tick extends StatefulWidget {
  const _Tick({required this.builder});
  final Widget Function(BuildContext context, DateTime now) builder;
  @override
  State<_Tick> createState() => _TickState();
}

class _TickState extends State<_Tick> {
  Timer? _t;
  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, DateTime.now());
}

// ------------------------------------------------------------------ 1. expected cost
/// Live "Expected cost ₹1,100 – ₹1,450" card with one row per work item. Re-asks the estimate (debounced) whenever the
/// trades, the texts or the city change. The ⓘ explains where the number comes from.
class ExpectedCostCard extends StatefulWidget {
  const ExpectedCostCard({super.key, required this.api, required this.trades, required this.texts, this.city, this.locality, this.urgentFee = 0, this.debounce = const Duration(milliseconds: 600), this.onEstimate});
  final Api api;
  final List<String> trades;

  /// One per trade (already combined with the template hints, see [estimateText]).
  final List<String?> texts;
  final String? city, locality;

  /// Shown as an extra line when the job is urgent.
  final int urgentFee;
  final Duration debounce;

  /// Called with every estimate that arrives (the parent reads the server's urgent fee from it).
  final ValueChanged<Json>? onEstimate;
  @override
  State<ExpectedCostCard> createState() => _ExpectedCostCardState();
}

class _ExpectedCostCardState extends State<ExpectedCostCard> {
  Json? _est;
  Timer? _timer;
  String _sig = '';
  int _seq = 0;

  String _signature() => '${widget.trades.join(',')}|${widget.texts.join('¦')}|${widget.city ?? ''}|${widget.locality ?? ''}';

  @override
  void initState() {
    super.initState();
    _sig = _signature();
    _fetch();
  }

  @override
  void didUpdateWidget(ExpectedCostCard old) {
    super.didUpdateWidget(old);
    final s = _signature();
    if (s == _sig) return;
    _sig = s;
    _timer?.cancel();
    _timer = Timer(widget.debounce, _fetch);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _fetch() async {
    final seq = ++_seq;
    if (widget.trades.isEmpty) return;
    try {
      final e = await widget.api.priceEstimate(widget.trades, widget.locality, texts: widget.texts, city: (widget.city ?? '').isEmpty ? null : widget.city);
      if (!mounted || seq != _seq) return;
      setState(() => _est = e);
      widget.onEstimate?.call(e);
    } catch (_) {
      // the card simply stays as it was: an estimate must never block posting
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final e = _est;
    final items = ((e?['items'] as List?) ?? const []).cast<Json>();
    final city = '${e?['city'] ?? widget.city ?? ''}'.trim();
    final noQuantity = widget.texts.any((t) => !RegExp(r'\d').hasMatch(t ?? ''));
    return AppCard(
      key: const ValueKey('expectedCost'),
      color: BC.moneySoft,
      borderColor: BC.moneySoft,
      padding: const EdgeInsets.fromLTRB(16, 8, 4, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(l.f1ExpectedCost, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, color: BC.money, fontSize: 16))),
          InfoTip(title: l.f1ExpectedCost, text: city.isEmpty ? l.f1ExpectedExplainGeneric : l.f1ExpectedExplain(city)),
        ]),
        if (e == null)
          Padding(padding: const EdgeInsets.only(right: 12, bottom: 4), child: Text(l.f1ExpectedWorking, style: const TextStyle(color: BC.inkSoft, fontSize: 15)))
        else
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              MoneyText.range(e['total_low_inr'] as num, e['total_high_inr'] as num, size: MoneySize.xl, color: BC.money),
              if (items.length > 1) ...[
                const SizedBox(height: 8),
                for (final (i, it) in items.indexed)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Row(children: [
                      Expanded(child: Text('${l.workN(i + 1)} · ${tradeLabel(l, it['trade'] as String)}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: BC.inkSoft, fontSize: 14))),
                      const SizedBox(width: 8),
                      Flexible(child: MoneyText.range(it['low_inr'] as num, it['high_inr'] as num, size: MoneySize.s, alignment: AlignmentDirectional.centerEnd)),
                    ]),
                  ),
              ],
              if (widget.urgentFee > 0) ...[
                const SizedBox(height: 6),
                Text(l.f1UrgentFeeLine(inr(widget.urgentFee)), style: const TextStyle(color: BC.pendingInk, fontWeight: FontWeight.w700, fontSize: 14)),
              ],
              if (noQuantity) ...[
                const SizedBox(height: 6),
                Text(l.f1ExpectedTip, key: const ValueKey('expectedTip'), style: const TextStyle(color: BC.inkSoft, fontSize: 13, height: 1.35)),
              ],
            ]),
          ),
      ]),
    );
  }
}

/// One line for the Finding-your-worker screen: "Expected ₹1,100–1,450 · quotes so far ₹1,300–1,500", with the ⓘ.
class ExpectedRangeLine extends StatelessWidget {
  const ExpectedRangeLine({super.key, required this.low, required this.high, this.quotes = const [], this.city});
  final num low, high;

  /// Prices of the quotes received so far.
  final List<num> quotes;
  final String? city;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final expected = inrRange(low, high);
    final text = quotes.isEmpty
        ? l.f1ExpectedOnly(expected)
        : l.f1ExpectedQuotes(expected, inrRange(quotes.reduce((a, b) => a < b ? a : b), quotes.reduce((a, b) => a > b ? a : b)));
    final c = (city ?? '').trim();
    return Container(
      key: const ValueKey('expectedLine'),
      padding: const EdgeInsets.fromLTRB(14, 2, 2, 2),
      decoration: BoxDecoration(color: BC.moneySoft, borderRadius: BorderRadius.circular(BC.r)),
      child: Row(children: [
        const Icon(Icons.payments_rounded, size: 20, color: BC.money),
        const SizedBox(width: 8),
        Expanded(child: Text(text, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, color: BC.money, fontSize: 14.5, height: 1.3))),
        InfoTip(title: l.f1ExpectedCost, text: c.isEmpty ? l.f1ExpectedExplainGeneric : l.f1ExpectedExplain(c)),
      ]),
    );
  }
}

// ------------------------------------------------------------------ 2. urgent
/// Red "Urgent · within 2 h" pill.
class UrgentBadge extends StatelessWidget {
  const UrgentBadge({super.key});
  @override
  Widget build(BuildContext context) =>
      StatusPill(key: const ValueKey('urgentBadge'), label: L.of(context).f1UrgentBadge, color: Colors.white, bg: BC.danger, icon: Icons.bolt_rounded);
}

/// The schedule-step switch: "Urgent — within 2 hours" with the fee shown clearly and an ⓘ.
class UrgentToggle extends StatelessWidget {
  const UrgentToggle({super.key, required this.on, required this.fee, required this.onChanged});
  final bool on;
  final int fee;
  final ValueChanged<bool> onChanged;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return AppCard(
      key: const ValueKey('urgentToggle'),
      color: on ? BC.danger.withValues(alpha: 0.07) : BC.card,
      borderColor: on ? BC.danger : BC.line,
      padding: const EdgeInsets.fromLTRB(14, 6, 4, 6),
      child: Row(children: [
        Icon(Icons.bolt_rounded, color: on ? BC.danger : BC.inkSoft, size: 28),
        const SizedBox(width: 8),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(l.f1UrgentTitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, height: 1.25)),
              const SizedBox(height: 2),
              Text(l.f1UrgentSub(inr(fee)), maxLines: 4, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: BC.inkSoft, height: 1.35)),
            ]),
          ),
        ),
        InfoTip(title: l.f1UrgentTitle, text: l.f1UrgentInfo(inr(fee))),
        Switch(value: on, onChanged: onChanged, activeTrackColor: BC.danger),
        const SizedBox(width: 4),
      ]),
    );
  }
}

/// Customer job screen: the live "1:58:12 left to hire" strip of an urgent job.
class UrgentCountdown extends StatelessWidget {
  const UrgentCountdown({super.key, required this.until, required this.fee});
  final String? until;
  final num fee;
  @override
  Widget build(BuildContext context) {
    final end = DateTime.tryParse(until ?? '');
    if (end == null) return const SizedBox.shrink();
    final l = L.of(context);
    return _Tick(builder: (ctx, now) {
      final left = end.difference(now);
      return Container(
        key: const ValueKey('urgentCountdown'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(color: BC.danger.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(BC.r), border: Border.all(color: BC.danger.withValues(alpha: 0.3))),
        child: Row(children: [
          const Icon(Icons.bolt_rounded, color: BC.danger, size: 24),
          const SizedBox(width: 8),
          Expanded(child: Text(l.f1UrgentLeft(countdownText(left)), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, color: BC.danger, fontSize: 15))),
          InfoTip(title: l.f1UrgentTitle, text: l.f1UrgentInfo(inr(fee))),
        ]),
      );
    });
  }
}

/// "Quote expires in 28:05" / "Quote expired" under an urgent quote.
class QuoteExpiry extends StatelessWidget {
  const QuoteExpiry({super.key, required this.expiresAt, this.worker = false});
  final String? expiresAt;

  /// Worker's own quote ("Your quote is valid for another …").
  final bool worker;
  @override
  Widget build(BuildContext context) {
    final end = DateTime.tryParse(expiresAt ?? '');
    if (end == null) return const SizedBox.shrink();
    final l = L.of(context);
    return _Tick(builder: (ctx, now) {
      final left = end.difference(now);
      final over = left.inSeconds <= 0;
      return Row(key: const ValueKey('quoteExpiry'), children: [
        Icon(over ? Icons.timer_off_rounded : Icons.timer_outlined, size: 16, color: over ? BC.danger : BC.pendingInk),
        const SizedBox(width: 6),
        Expanded(
          child: Text(over ? l.f1QuoteExpired : (worker ? l.f1UrgentQuoteLeft(countdownText(left)) : l.f1QuoteExpiresIn(countdownText(left))),
              maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: over ? BC.danger : BC.pendingInk)),
        ),
      ]);
    });
  }
}

/// The urgent window ended with nobody hired: the fee is refunded and the customer decides whether the job stays open.
class UrgentLapsedBanner extends StatelessWidget {
  const UrgentLapsedBanner({super.key, required this.fee, required this.onKeepOpen, required this.onCancel});
  final num fee;
  final VoidCallback onKeepOpen, onCancel;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Container(
      key: const ValueKey('urgentLapsed'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: BC.pendingSoft, borderRadius: BorderRadius.circular(BC.r), border: Border.all(color: BC.pending.withValues(alpha: 0.5))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.hourglass_disabled_rounded, color: BC.pendingInk, size: 24),
          const SizedBox(width: 10),
          Expanded(child: Text(l.f1UrgentLapsed(inr(fee)), style: const TextStyle(color: BC.pendingInk, fontWeight: FontWeight.w700, fontSize: 15, height: 1.35))),
        ]),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 4, children: [
          FilledButton(onPressed: onKeepOpen, style: FilledButton.styleFrom(minimumSize: const Size(0, 44)), child: BtnLabel(l.f1KeepOpen)),
          TextButton(onPressed: onCancel, child: Text(l.cancelJob, style: const TextStyle(color: BC.danger))),
        ]),
      ]),
    );
  }
}

// ------------------------------------------------------------------ 3. customer reliability chip
/// "Priya · 4.8★ · 12 jobs · Pays on time" (or "Priya · New customer") with an ⓘ; a gentle amber line for risky customers
/// ("Cancelled 3 of last 5 jobs"). Renders nothing without a summary.
class CustomerChip extends StatelessWidget {
  const CustomerChip({super.key, required this.summary, this.compact = false});
  final Map<String, dynamic>? summary;

  /// Feed cards: no ⓘ button (the whole card is a tap target).
  final bool compact;

  /// The headline parts, in order (also used by tests).
  static List<String> parts(L l, Map<String, dynamic> s) {
    final out = <String>['${s['name'] ?? ''}'];
    if (s['is_new'] == true) return [...out, l.f1CustNew];
    final rating = s['rating'] as num?;
    if (rating != null) out.add('${rating.toStringAsFixed(1)}★');
    final jobs = (s['jobs_completed'] as num?)?.toInt() ?? 0;
    if (jobs > 0) out.add(l.f1CustJobs(jobs));
    if (s['pay'] == 'on_time') out.add(l.f1CustPaysOnTime);
    if (s['pay'] == 'late') out.add(l.f1CustPaysLate);
    if (out.length == 1) out.add(l.f1CustNew);
    return out;
  }

  /// The gentle warning, or null.
  static String? warning(L l, Map<String, dynamic> s) => switch (s['risk']) {
        'cancelled' => l.f1CustCancelled((s['cancelled_recent'] as num).toInt(), (s['recent_total'] as num).toInt()),
        'disputes' => l.f1CustDisputes((s['disputes'] as num).toInt()),
        'late_pay' => l.f1CustPaysLate,
        _ => null,
      };

  @override
  Widget build(BuildContext context) {
    final s = summary;
    if (s == null) return const SizedBox.shrink();
    final l = L.of(context);
    final warn = warning(l, s);
    final isNew = s['is_new'] == true;
    return Container(
      key: const ValueKey('customerChip'),
      padding: EdgeInsets.fromLTRB(10, 4, compact ? 10 : 0, 4),
      decoration: BoxDecoration(color: warn != null ? BC.pendingSoft : BC.closedSoft, borderRadius: BorderRadius.circular(BC.r)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(isNew ? Icons.person_add_alt_1_rounded : Icons.person_rounded, size: 18, color: warn != null ? BC.pendingInk : BC.inkSoft),
          const SizedBox(width: 6),
          Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: compact ? 4 : 0),
              child: Text(parts(l, s).join(' · '), maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: BC.ink, height: 1.3)),
            ),
          ),
          if (!compact) InfoTip(title: l.f1CustInfoTitle, text: isNew ? l.f1CustNewInfo : l.f1CustInfo),
        ]),
        if (warn != null)
          Padding(
            padding: EdgeInsets.only(bottom: compact ? 4 : 6, right: compact ? 0 : 10),
            child: Row(children: [
              const Icon(Icons.info_outline_rounded, size: 16, color: BC.pendingInk),
              const SizedBox(width: 6),
              Expanded(child: Text(warn, key: const ValueKey('customerWarning'), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: BC.pendingInk))),
            ]),
          ),
      ]),
    );
  }
}
