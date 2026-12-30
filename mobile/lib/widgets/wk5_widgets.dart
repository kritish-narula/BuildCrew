import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/money.dart';
import '../core/theme.dart';
import '../l10n/gen/app_localizations.dart';
import 'common.dart';
import 'media.dart' show inr;
import 'pay3_widgets.dart' show balanceMethodText;
import 'schedule.dart' show fmtDate;

/// Worker side of payment v3, made impossible to miss (owner request wk5):
///  * [BalanceConfirmCard]: "Paisa mila?" with two big buttons, on the worker home and at the top of the job screen;
///  * [BonusHero]: the big green "₹56 bonus on 1 Jan" card (home + top of earnings), with a one-time count-up;
///  * [BonusPill] / [BonusStrip]: "+ up to ₹20 bonus" on feed cards and job detail for homeowner (single) jobs;
///  * [BonusSuccessView]: the celebration after "Paisa mila" (+ rating).
/// JSON: assignment `balance` (worker view, backend domain/balance.py `view`), earnings `visit_bonus` (domain/bonus.py).
/// Everything wraps at 320 dp and 1.5x text; every tap target is at least 48 dp.

/// Darker end of the bonus gradient: white text on it is well above 4.5:1.
const bonusGreenDark = Color(0xFF0B5A2A);

/// True when the worker still has to answer "Paisa mila / Nahi mila" for this hire: a homeowner job that is done, the
/// advance still held, and the balance not yet confirmed or reported ('due' = customer silent, 'marked' = customer
/// says paid). A "Nahi mila" ('not_paid') stays on the job screen only.
bool awaitingBalanceConfirm(Json a) {
  final bal = a['balance'];
  if (bal is! Map || a['kind'] == 'refix') return false;
  final job = a['job'];
  if (job is! Map || job['status'] != 'completed') return false;
  if (bal['due'] != true) return false;
  final st = bal['state'] as String? ?? 'due';
  if (st != 'due' && st != 'marked') return false;
  final adv = bal['advance_state'] as String?;
  return adv == null || adv == 'held';
}

/// Customer marked "paid" first, then the oldest.
List<Json> sortBalanceConfirms(Iterable<Json> xs) {
  int rank(Json a) => ((a['balance'] as Map)['state'] == 'marked') ? 0 : 1;
  return xs.toList()..sort((x, y) => rank(x).compareTo(rank(y)));
}

/// "1 Jan" (in the app language) from an ISO date, or the 1st of next month when unknown.
String bonusPayDay(String? iso) {
  final d = DateTime.tryParse(iso ?? '') ?? MoneyRules.bonusPayDate(MoneyRules.monthOf(DateTime.now()));
  return fmtDate('d MMM', d);
}

String _first(String? name) => ((name ?? '').trim().split(' ').firstOrNull ?? '').trim();

/// The max visit bonus per job, in rupees (city default when the server did not send one).
num maxBonusInr([Json? bonus]) => (bonus?['max_per_job_inr'] as num?) ?? MoneyRules.inr(MoneyRules.visitBonus(null));

/// "Paisa mila?" — one card per finished homeowner job waiting for the worker's answer.
class BalanceConfirmCard extends StatelessWidget {
  const BalanceConfirmCard({super.key, required this.a, required this.onPaid, required this.onNotPaid, this.busy = false});
  final Json a;
  final VoidCallback onPaid, onNotPaid;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final aid = '${a['id']}';
    final bal = (a['balance'] as Map).cast<String, dynamic>();
    final job = (a['job'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
    final amount = (bal['amount_inr'] as num?) ?? 0;
    final advance = (bal['advance_inr'] as num?) ?? 0;
    final name = _first((bal['customer_name'] as String?) ?? (a['customer_name'] as String?));
    final who = name.isEmpty ? '—' : name;
    final trades = [for (final t in (job['trades'] as List?) ?? const []) tradeLabel(l, t is Map ? '${t['code']}' : '$t')].toSet().join(', ');
    final jobLine = [if (trades.isNotEmpty) trades, if ((job['locality'] as String?)?.isNotEmpty == true) job['locality'] as String].join(' · ');
    final marked = bal['state'] == 'marked';
    final body = marked ? l.wk5PayCardMarked(who, inr(amount), balanceMethodText(l, bal['method'] as String?)) : l.wk5PayCardDue(inr(amount), who);
    return Container(
      key: ValueKey('balanceConfirm-$aid'),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: BC.card,
        borderRadius: BorderRadius.circular(BC.rMd),
        border: Border.all(color: BC.money, width: 2),
        boxShadow: BC.softShadow,
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Container(
          color: BC.money,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(children: [
            const Icon(Icons.currency_rupee_rounded, color: Colors.white, size: 28),
            const SizedBox(width: 8),
            Expanded(
              child: Text(l.wk5PayCardTitle, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: context.tt.titleLarge!.copyWith(color: Colors.white, fontWeight: FontWeight.w800)),
            ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (jobLine.isNotEmpty) Text(jobLine, maxLines: 2, overflow: TextOverflow.ellipsis, style: BC.subtle),
            const SizedBox(height: 4),
            Text(body, style: context.tt.titleMedium!.copyWith(fontWeight: FontWeight.w800, color: BC.ink, height: 1.3)),
            if (advance > 0) ...[
              const SizedBox(height: 4),
              Text(l.wk5PayCardAdvance(inr(advance)), style: context.tt.bodyMedium!.copyWith(color: BC.inkSoft, height: 1.35)),
            ],
            const SizedBox(height: 14),
            PrimaryButton(
              key: ValueKey('paisaMila-$aid'),
              big: true,
              color: BC.money,
              icon: Icons.check_circle_rounded,
              label: l.mPaisaMila,
              busy: busy,
              onPressed: onPaid,
            ),
            const SizedBox(height: 8),
            SecondaryButton(
              key: ValueKey('nahiMila-$aid'),
              color: BC.danger,
              icon: Icons.report_gmailerrorred_rounded,
              label: l.mNahiMila,
              onPressed: busy ? null : onNotPaid,
            ),
          ]),
        ),
      ]),
    );
  }
}

/// Big, green, motivating: "Your bonus this month ₹56 — Bonus on 1 Jan", what is still waiting, the month's progress and
/// a nudge to keep working through BuildCrew. [bonus] = earnings `visit_bonus` (null = not loaded yet: the "earn up to
/// ₹20" state). Shown even at ₹0.
class BonusHero extends StatelessWidget {
  const BonusHero({super.key, required this.bonus, this.onTap});
  final Json? bonus;
  final VoidCallback? onTap;

  /// The amount counts up from ₹0 the first time the card appears in this app run (a single, finite animation).
  /// Tests may switch it off.
  static bool countUp = true;
  static bool _played = false;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final b = bonus ?? const <String, dynamic>{};
    final amount = (b['this_month_inr'] as num?) ?? 0;
    final n = ((b['this_month_jobs'] as num?) ?? 0).toInt();
    final awaiting = (b['awaiting_rating_up_to_inr'] as num?) ?? 0;
    final pending = (b['pending_inr'] as num?) ?? 0;
    final max = maxBonusInr(bonus);
    final zero = amount <= 0 && n == 0;
    final payOn = l.wk5BonusOn(bonusPayDay(b['pay_on'] as String?));
    const white = Colors.white;
    final white90 = Colors.white.withValues(alpha: 0.95);
    final lines = <String>[
      if (awaiting > 0) l.wk5BonusWaitingRating(inr(awaiting)),
      if (pending > 0) l.wk5BonusWaitingPay(inr(pending)),
      if (!zero) l.wk5BonusProgress('$n', inr(amount), inr(max)),
    ];
    final nudge = zero ? l.wk5BonusZero(inr(max)) : l.wk5BonusNudge(inr(max));
    final bigStyle = context.tt.displayLarge!.copyWith(color: white, fontSize: 44, fontWeight: FontWeight.w800, height: 1.1, fontFeatures: BC.tabular);
    final semantics = [l.wk5BonusHeroTitle, zero ? '+${inr(max)} ${l.wk5BonusPerJob}' : inr(amount), if (!zero) payOn, ...lines, nudge].join('. ');
    return Semantics(
      key: const ValueKey('bonusHero'),
      button: onTap != null,
      label: semantics,
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(BC.rLg),
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: const BoxDecoration(
            gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [BC.money, bonusGreenDark]),
            boxShadow: BC.softShadow,
          ),
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 14, 16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.2), shape: BoxShape.circle),
                    child: const Icon(Icons.card_giftcard_rounded, color: white, size: 26),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(l.wk5BonusHeroTitle, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: context.tt.titleMedium!.copyWith(color: white, fontWeight: FontWeight.w800)),
                  ),
                  const Icon(Icons.auto_awesome_rounded, color: Color(0xFFFDE68A), size: 22),
                  if (onTap != null) const Icon(Icons.chevron_right_rounded, color: white, size: 28),
                ]),
                const SizedBox(height: 8),
                Wrap(spacing: 10, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: zero
                        ? Text('+${inr(max)}', key: const ValueKey('bonusHeroAmount'), maxLines: 1, style: bigStyle)
                        : _CountUp(key: const ValueKey('bonusHeroAmount'), value: amount, style: bigStyle),
                  ),
                  Text(zero ? l.wk5BonusPerJob : payOn, maxLines: 2, overflow: TextOverflow.ellipsis,
                      style: context.tt.titleMedium!.copyWith(color: white, fontWeight: FontWeight.w700)),
                ]),
                for (final t in lines) ...[
                  const SizedBox(height: 2),
                  Text(t, style: context.tt.bodyMedium!.copyWith(color: white90, fontWeight: FontWeight.w600, height: 1.35)),
                ],
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                  decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(BC.rSm)),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Icon(Icons.star_rounded, color: Color(0xFFFDE68A), size: 20),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(nudge, key: const ValueKey('bonusHeroNudge'),
                          style: context.tt.bodyMedium!.copyWith(color: white, fontWeight: FontWeight.w700, height: 1.35)),
                    ),
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Worker home (Jobs tab): ONE compact green line — gift icon, "Your bonus this month" and the amount on the right
/// ("+₹56"; "+₹20/job" while the month is still at ₹0, so it stays motivating). Nothing else; tap = the Earnings tab,
/// where the big [BonusHero] explains it. [bonus] = earnings `visit_bonus` (null = not loaded yet).
class BonusLine extends StatelessWidget {
  const BonusLine({super.key, required this.bonus, this.onTap});
  final Json? bonus;
  final VoidCallback? onTap;

  /// The right-hand value: "+₹56", or "+₹20/job" at ₹0.
  static String valueText(L l, Json? bonus) {
    final amount = (bonus?['this_month_inr'] as num?) ?? 0;
    return amount <= 0 ? l.feedPerJob(inr(maxBonusInr(bonus))) : '+${inr(amount)}';
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final value = valueText(l, bonus);
    const white = Colors.white;
    return Semantics(
      key: const ValueKey('bonusLine'),
      button: onTap != null,
      label: '${l.wk5BonusHeroTitle}: $value',
      onTap: onTap,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(BC.r),
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: const BoxDecoration(
            gradient: LinearGradient(begin: Alignment.centerLeft, end: Alignment.centerRight, colors: [BC.money, bonusGreenDark]),
          ),
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 64),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                child: Row(children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.2), shape: BoxShape.circle),
                    child: const Icon(Icons.card_giftcard_rounded, color: white, size: 24),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 3,
                    child: Text(l.wk5BonusHeroTitle, maxLines: 2, overflow: TextOverflow.ellipsis,
                        style: context.tt.titleMedium!.copyWith(color: white, fontWeight: FontWeight.w800, height: 1.2)),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    flex: 2,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(value, key: const ValueKey('bonusLineAmount'), maxLines: 1,
                            style: context.tt.headlineMedium!.copyWith(color: white, fontSize: 28, fontWeight: FontWeight.w900, height: 1.1, fontFeatures: BC.tabular)),
                      ),
                    ),
                  ),
                  if (onTap != null) const Icon(Icons.chevron_right_rounded, color: white, size: 26),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The amount, counting up once from ₹0 (≈0.9 s, then it stays still). Later changes animate to the new value once.
class _CountUp extends StatefulWidget {
  const _CountUp({super.key, required this.value, required this.style});
  final num value;
  final TextStyle style;
  @override
  State<_CountUp> createState() => _CountUpState();
}

class _CountUpState extends State<_CountUp> {
  late final double _from;

  @override
  void initState() {
    super.initState();
    final animate = BonusHero.countUp && !BonusHero._played && widget.value > 0;
    _from = animate ? 0 : widget.value.toDouble();
    if (animate) BonusHero._played = true;
  }

  @override
  Widget build(BuildContext context) {
    final end = widget.value.toDouble();
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: _from, end: end),
      duration: const Duration(milliseconds: 900),
      curve: Curves.easeOutCubic,
      builder: (c, v, _) => Text(v >= end ? inr(widget.value) : inr(v.round()), maxLines: 1, style: widget.style),
    );
  }
}

/// Bright green "+ up to ₹20 bonus" pill for homeowner (single) jobs on feed cards. [compact]: the smaller pill on the
/// job card's money line (same green, same text).
class BonusPill extends StatelessWidget {
  const BonusPill({super.key, required this.amount, this.compact = false});
  final num amount;
  final bool compact;
  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('bonusPill'),
        padding: compact ? const EdgeInsets.symmetric(horizontal: 8, vertical: 2) : const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(color: BC.money, borderRadius: BorderRadius.circular(999)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.card_giftcard_rounded, color: Colors.white, size: compact ? 14 : 16),
          SizedBox(width: compact ? 4 : 5),
          Flexible(
            child: Text(L.of(context).wk5BonusPill(inr(amount)), maxLines: compact ? 1 : 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Colors.white, fontSize: compact ? 13 : 14, fontWeight: FontWeight.w800, height: compact ? 1.35 : 1.2)),
          ),
        ]),
      );
}

/// Job detail: green strip "Do this job on BuildCrew: bonus up to ₹20 at month end".
class BonusStrip extends StatelessWidget {
  const BonusStrip({super.key, required this.max});
  final num max;
  @override
  Widget build(BuildContext context) => Container(
        key: const ValueKey('bonusStrip'),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          gradient: const LinearGradient(colors: [BC.money, bonusGreenDark]),
          borderRadius: BorderRadius.circular(BC.r),
        ),
        child: Row(children: [
          const Icon(Icons.card_giftcard_rounded, color: Colors.white, size: 26),
          const SizedBox(width: 10),
          Expanded(
            child: Text(L.of(context).wk5BonusStrip(inr(max)),
                style: context.tt.titleSmall!.copyWith(color: Colors.white, fontWeight: FontWeight.w800, height: 1.3)),
          ),
        ]),
      );
}

/// After "Paisa mila" (and the rating): "+₹16 Bonus added! You get it on 1 Jan" + "₹25 advance is on its way".
/// [balance] = the worker's balance view returned by `confirmBalance` (carries `advance_inr` and `visit_bonus`).
/// Static celebration icons only (no endless animation).
class BonusSuccessView extends StatelessWidget {
  const BonusSuccessView({super.key, required this.balance, required this.onDone});
  final Json balance;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final vb = (balance['visit_bonus'] as Map?)?.cast<String, dynamic>();
    final hasBonus = vb != null && vb['status'] != 'forfeited';
    final rated = hasBonus && vb?['basis'] != null;
    final amount = (vb?['amount_inr'] as num?) ?? 0;
    final max = (vb?['max_inr'] as num?) ?? amount;
    final day = bonusPayDay(vb?['pay_on'] as String?);
    final advance = (balance['advance_inr'] as num?) ?? 0;
    const gold = Color(0xFFF59E0B);
    return Column(key: const ValueKey('bonusSuccess'), mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const ExcludeSemantics(
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(Icons.auto_awesome_rounded, color: gold, size: 26),
          SizedBox(width: 8),
          Icon(Icons.celebration_rounded, color: BC.money, size: 56),
          SizedBox(width: 8),
          Icon(Icons.auto_awesome_rounded, color: BC.brand, size: 26),
        ]),
      ),
      const SizedBox(height: 6),
      Text(l.wk5SuccessTitle, textAlign: TextAlign.center, style: context.tt.titleLarge!.copyWith(fontWeight: FontWeight.w800)),
      if (hasBonus) ...[
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(color: BC.moneySoft, borderRadius: BorderRadius.circular(BC.rMd), border: Border.all(color: BC.money, width: 1.5)),
          child: Column(children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(rated ? '+${inr(amount)}' : l.wk5SuccessUpTo(inr(max)), key: const ValueKey('bonusSuccessAmount'), maxLines: 1,
                  style: context.tt.displayLarge!.copyWith(color: bonusGreenDark, fontSize: 44, fontWeight: FontWeight.w800, height: 1.1)),
            ),
            Text(l.wk5SuccessBonusAdded, textAlign: TextAlign.center,
                style: context.tt.titleMedium!.copyWith(color: bonusGreenDark, fontWeight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(rated ? l.wk5SuccessPayOn(day) : l.wk5SuccessAfterRating(day), key: const ValueKey('bonusSuccessWhen'), textAlign: TextAlign.center,
                style: context.tt.bodyLarge!.copyWith(color: BC.ink, fontWeight: FontWeight.w600, height: 1.35)),
          ]),
        ),
      ],
      if (advance > 0) ...[
        const SizedBox(height: 12),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.bolt_rounded, color: BC.money, size: 22),
          const SizedBox(width: 6),
          Expanded(
            child: Text(l.wk5SuccessAdvance(inr(advance)), key: const ValueKey('bonusSuccessAdvance'),
                style: context.tt.bodyLarge!.copyWith(color: BC.ink, fontWeight: FontWeight.w700, height: 1.35)),
          ),
        ]),
      ],
      const SizedBox(height: 16),
      PrimaryButton(key: const ValueKey('bonusSuccessOk'), color: BC.money, icon: Icons.thumb_up_alt_rounded, label: l.ok, onPressed: onDone),
    ]);
  }
}
