import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/api.dart';
import '../core/app_state.dart';
import '../core/money.dart';
import '../core/theme.dart';
import '../l10n/gen/app_localizations.dart';
import 'common.dart';
import 'media.dart' show inr;
import 'schedule.dart' show fmtDate, monthYear;

/// Payment v3 ("25% advance", homeowner jobs) building blocks:
///  * customer: pay-later box, quote split line, "How you pay" card, the direct-payment card with the UPI deep link and the
///    "I've paid" sheet;
///  * worker: "You get 100%" split banner, "Did you get ₹75?" prompt, add-UPI nudge + UPI ID card, visit bonus card.
/// JSON: payment view (`scheme`, `advance_inr`, `balance_inr`, `visiting_fee_inr`), `assignment.balance` (backend
/// domain/balance.py `view`), earnings `visit_bonus` (domain/bonus.py `worker_view`). Every row wraps (320 dp, 1.5x text).

bool isAdvancePay(Json? p) => p != null && p['scheme'] == 'advance';

String _first(String? name) => ((name ?? '').trim().split(' ').firstOrNull ?? '').trim();

String balanceMethodText(L l, String? m) => m == 'cash' ? l.p3MethodCash : l.p3MethodUpi;

/// "confirmed by worker" etc. for receipts / bills.
String directStateText(L l, String? s) => switch (s) {
      'marked' => l.p3StMarked,
      'confirmed' => l.p3StConfirmed,
      'auto' => l.p3StAuto,
      'not_paid' => l.p3StNotPaid,
      'settled' => l.p3StSettled,
      _ => l.p3StDue,
    };

/// Separate box under the "Pay now" total: "Pay later directly to Ramesh: ₹75 — after the work, by UPI or cash".
class PayLaterBox extends StatelessWidget {
  const PayLaterBox({super.key, required this.workerName, required this.amount});
  final String workerName;
  final num amount;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Container(
      key: const ValueKey('payLaterBox'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: BC.infoSoft, borderRadius: BorderRadius.circular(BC.rMd), border: Border.all(color: BC.info.withValues(alpha: 0.35))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.handshake_rounded, color: BC.info, size: 26),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l.p3PayLaterTitle(_first(workerName).isEmpty ? workerName : _first(workerName), inr(amount)),
                style: context.tt.titleMedium!.copyWith(color: BC.info, fontWeight: FontWeight.w800, height: 1.3)),
            const SizedBox(height: 2),
            Text(l.p3PayLaterSub, style: context.tt.bodyMedium!.copyWith(color: BC.inkSoft, height: 1.35)),
          ]),
        ),
      ]),
    );
  }
}

/// Under a quote: "You pay ₹119 now, ₹75 to the worker after the work". [split] = the bid's `split` from the server.
class QuoteSplitLine extends StatelessWidget {
  const QuoteSplitLine({super.key, required this.split});
  final Json split;
  @override
  Widget build(BuildContext context) => Row(key: const ValueKey('quoteSplit'), crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.call_split_rounded, size: 18, color: BC.info),
        const SizedBox(width: 6),
        Expanded(
          child: Text(L.of(context).p3QuoteSplit(inr((split['now_inr'] as num?) ?? 0), inr((split['later_inr'] as num?) ?? 0)),
              style: context.tt.bodyMedium!.copyWith(color: BC.info, fontWeight: FontWeight.w700, height: 1.3)),
        ),
      ]);
}

/// Post-a-job review step: how paying works, without any price guess (the workers send their price).
class HowYouPayCard extends StatelessWidget {
  const HowYouPayCard({super.key, this.visitingFee = 20, this.advancePct = MoneyRules.advancePct});
  final num visitingFee;
  final int advancePct;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    Widget row(IconData icon, String t) => Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: 22, color: BC.money),
            const SizedBox(width: 10),
            Expanded(child: Text(t, style: context.tt.bodyLarge!.copyWith(height: 1.35))),
          ]),
        );
    return AppCard(
      key: const ValueKey('howYouPay'),
      color: BC.moneySoft,
      borderColor: BC.money.withValues(alpha: 0.3),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(l.p3HowYouPayTitle, style: context.tt.titleMedium!.copyWith(color: BC.money, fontWeight: FontWeight.w800)),
        row(Icons.request_quote_rounded, l.p3HowYouPayQuotes),
        row(Icons.lock_rounded, l.p3HowYouPayNow('$advancePct', inr(visitingFee))),
        row(Icons.handshake_rounded, l.p3HowYouPayLater),
      ]),
    );
  }
}

/// Customer job screen, after the work: pay the balance directly. [balance] = `assignment.balance` (customer view).
class DirectPayCard extends StatelessWidget {
  const DirectPayCard({super.key, required this.balance, required this.onPaid, this.busy = false});
  final Json balance;
  final Future<void> Function(String method, String? utr) onPaid;
  final bool busy;

  Future<void> _upi(BuildContext context) async {
    final l = L.of(context);
    final vpa = balance['worker_upi'] as String?;
    final name = (balance['worker_name'] as String?) ?? 'Worker';
    if (vpa == null || vpa.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l.p3NoWorkerUpi(_first(name)))));
      return;
    }
    final link = MoneyRules.upiLink(
        vpa: vpa, name: name, amountPaise: MoneyRules.paise((balance['amount_inr'] as num?) ?? 0), note: 'BuildCrew ${balance['job_ref'] ?? ''}'.trim());
    var opened = false;
    try {
      opened = await launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication);
    } catch (_) {
      opened = false;
    }
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l.p3NoUpiApp)));
    }
  }

  Future<void> _mark(BuildContext context, String method) async {
    final r = await showBalancePaidSheet(context, amount: (balance['amount_inr'] as num?) ?? 0, initialMethod: method);
    if (r == null) return;
    await onPaid(r.$1, r.$2);
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final st = balance['state'] as String? ?? 'due';
    final amount = (balance['amount_inr'] as num?) ?? 0;
    final name = _first(balance['worker_name'] as String?);
    final who = name.isEmpty ? 'Worker' : name;
    final hasUpi = ((balance['worker_upi'] as String?) ?? '').isNotEmpty;
    final Color tone = switch (st) { 'confirmed' || 'auto' || 'settled' => BC.money, 'not_paid' => BC.danger, 'marked' => BC.pendingInk, _ => BC.brandDark };
    Widget status(IconData icon, String t, {Color? color}) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 22, color: color ?? tone),
          const SizedBox(width: 8),
          Expanded(child: Text(t, style: context.tt.bodyLarge!.copyWith(color: color ?? tone, fontWeight: FontWeight.w700, height: 1.35))),
        ]);
    final children = <Widget>[
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        IconBadge(Icons.handshake_rounded, color: tone, size: 44),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l.p3PayDirectTitle(inr(amount), who), style: context.tt.titleLarge!.copyWith(fontWeight: FontWeight.w800, height: 1.25)),
            const SizedBox(height: 2),
            Text(l.p3FullPrice(inr((balance['price_inr'] as num?) ?? 0)), style: context.tt.bodyMedium!.copyWith(color: BC.inkSoft)),
          ]),
        ),
      ]),
      const SizedBox(height: 12),
    ];
    if (st == 'due') {
      children.addAll([
        Text(l.p3PayDirectSub, style: context.tt.bodyMedium!.copyWith(color: BC.inkSoft, height: 1.35)),
        if (!hasUpi) ...[
          const SizedBox(height: 8),
          InfoBanner(icon: Icons.info_outline_rounded, color: BC.pendingInk, text: l.p3NoWorkerUpi(who)),
        ],
        const SizedBox(height: 12),
        if (hasUpi) ...[
          PrimaryButton(key: const ValueKey('payByUpiBtn'), color: BC.money, icon: Icons.qr_code_2_rounded, label: l.p3PayByUpi, onPressed: () => _upi(context)),
          const SizedBox(height: 10),
        ],
        Wrap(spacing: 10, runSpacing: 10, children: [
          SecondaryButton(
              key: const ValueKey('ivePaidBtn'), expand: false, icon: Icons.check_circle_outline_rounded, label: l.p3IvePaid(inr(amount)),
              onPressed: busy ? null : () => _mark(context, 'upi')),
          SecondaryButton(
              key: const ValueKey('paidCashBtn'), expand: false, icon: Icons.payments_outlined, label: l.p3PaidInCash,
              onPressed: busy ? null : () => _mark(context, 'cash')),
        ]),
      ]);
    } else if (st == 'marked') {
      children.addAll([
        status(Icons.hourglass_top_rounded, l.p3MarkedWaiting(inr(amount), balanceMethodText(l, balance['method'] as String?), who)),
        const SizedBox(height: 6),
        Text(l.p3AutoIn(who, ((balance['auto_release_hours'] as num?) ?? MoneyRules.balanceAutoReleaseHours).toInt()), style: BC.caption),
      ]);
    } else if (st == 'not_paid') {
      children.addAll([
        status(Icons.report_gmailerrorred_rounded, l.p3NotPaidCustomer(who, inr(amount))),
        const SizedBox(height: 12),
        if (hasUpi) ...[
          PrimaryButton(color: BC.money, icon: Icons.qr_code_2_rounded, label: l.p3PayByUpi, onPressed: () => _upi(context)),
          const SizedBox(height: 10),
        ],
        SecondaryButton(icon: Icons.check_circle_outline_rounded, label: l.p3IvePaid(inr(amount)), onPressed: busy ? null : () => _mark(context, 'upi')),
      ]);
    } else if (st == 'confirmed') {
      children.add(status(Icons.verified_rounded, l.p3ConfirmedBy(who)));
    } else if (st == 'auto') {
      children.add(status(Icons.verified_rounded, l.p3AutoConfirmedLine));
    } else {
      children.add(status(Icons.gavel_rounded, l.p3SettledLine));
    }
    return AppCard(
      key: const ValueKey('directPayCard'),
      borderColor: tone.withValues(alpha: 0.4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
    );
  }
}

/// "How did you pay ₹75?": UPI (optional 12-digit reference) or cash. Returns (method, utr) or null when dismissed.
Future<(String, String?)?> showBalancePaidSheet(BuildContext context, {required num amount, String initialMethod = 'upi'}) =>
    showModalBottomSheet<(String, String?)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => _BalancePaidSheet(amount: amount, initialMethod: initialMethod),
    );

class _BalancePaidSheet extends StatefulWidget {
  const _BalancePaidSheet({required this.amount, required this.initialMethod});
  final num amount;
  final String initialMethod;
  @override
  State<_BalancePaidSheet> createState() => _BalancePaidSheetState();
}

class _BalancePaidSheetState extends State<_BalancePaidSheet> {
  late String _method = widget.initialMethod == 'cash' ? 'cash' : 'upi';
  final _utr = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _utr.dispose();
    super.dispose();
  }

  void _submit() {
    final l = L.of(context);
    final ref = _utr.text.replaceAll(' ', '').trim();
    if (_method == 'upi' && ref.isNotEmpty && !MoneyRules.validUtr(ref)) {
      setState(() => _error = l.p3UtrInvalid);
      return;
    }
    Navigator.pop(context, (_method, _method == 'upi' && ref.isNotEmpty ? ref : null));
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    Widget choice(String id, IconData icon, String label) {
      final on = _method == id;
      return Expanded(
        child: Material(
          color: on ? BC.brandSoft : Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(BC.r), side: BorderSide(color: on ? BC.brand : BC.line, width: on ? 2 : 1.2)),
          child: InkWell(
            key: ValueKey('balanceMethod-$id'),
            borderRadius: BorderRadius.circular(BC.r),
            onTap: () => setState(() {
              _method = id;
              _error = null;
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
              child: Column(children: [
                Icon(icon, size: 30, color: on ? BC.brandDark : BC.inkSoft),
                const SizedBox(height: 4),
                Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              ]),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(key: const ValueKey('balancePaidSheet'), mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(l.p3SheetTitle(inr(widget.amount)), style: context.tt.titleLarge!.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 14),
          Row(children: [
            choice('upi', Icons.qr_code_2_rounded, l.p3Upi),
            const SizedBox(width: 10),
            choice('cash', Icons.payments_outlined, l.p3Cash),
          ]),
          if (_method == 'upi') ...[
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('utrField'),
              controller: _utr,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(12)],
              decoration: InputDecoration(labelText: l.p3UtrLabel, helperText: l.p3UtrHelp, helperMaxLines: 2, errorText: _error, errorMaxLines: 2),
              onChanged: (_) {
                if (_error != null) setState(() => _error = null);
              },
            ),
          ],
          const SizedBox(height: 16),
          PrimaryButton(key: const ValueKey('confirmPaidBtn'), color: BC.money, icon: Icons.check_rounded, label: l.p3ConfirmPaid, onPressed: _submit),
        ]),
      ),
    );
  }
}

/// Worker, after the work: "Did you get ₹75 from Priya?" — Paisa mila ✓ / Nahi mila. [balance] = `assignment.balance` (worker view).
class WorkerBalancePrompt extends StatelessWidget {
  const WorkerBalancePrompt({super.key, required this.balance, required this.onAnswer, this.busy = false});
  final Json balance;
  final Future<void> Function(bool paid) onAnswer;
  final bool busy;

  Future<void> _nahi(BuildContext context) async {
    final l = L.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(l.p3NahiTitle),
        content: Text(l.p3NahiBody, style: const TextStyle(fontSize: 16, height: 1.4)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(l.cancel)),
          FilledButton(onPressed: () => Navigator.pop(c, true), style: FilledButton.styleFrom(backgroundColor: BC.danger), child: Text(l.mNahiMila)),
        ],
      ),
    );
    if (ok == true) await onAnswer(false);
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final st = balance['state'] as String? ?? 'due';
    final amount = (balance['amount_inr'] as num?) ?? 0;
    final cust = (balance['customer_name'] as String?) ?? '';
    final advance = (balance['advance_inr'] as num?) ?? 0;
    if (st == 'confirmed' || st == 'auto' || st == 'settled') {
      return InfoBanner(key: const ValueKey('workerBalanceDone'), icon: Icons.verified_rounded, color: BC.money, text: l.p3WorkerConfirmed(inr(advance)));
    }
    final reported = st == 'not_paid';
    return AppCard(
      key: const ValueKey('workerBalancePrompt'),
      color: reported ? BC.pendingSoft : BC.card,
      borderColor: reported ? BC.pending.withValues(alpha: 0.5) : BC.money.withValues(alpha: 0.4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(l.p3WorkerAsk(inr(amount), cust), style: context.tt.titleLarge!.copyWith(fontWeight: FontWeight.w800, height: 1.25)),
        const SizedBox(height: 4),
        if (st == 'marked')
          Text(l.p3WorkerMarked(cust, balanceMethodText(l, balance['method'] as String?)),
              style: context.tt.bodyLarge!.copyWith(color: BC.money, fontWeight: FontWeight.w700))
        else if (reported)
          Text(l.p3WorkerNotPaid, style: context.tt.bodyMedium!.copyWith(color: BC.pendingInk, fontWeight: FontWeight.w600, height: 1.35))
        else
          Text(l.p3WorkerAskSub, style: context.tt.bodyMedium!.copyWith(color: BC.inkSoft)),
        const SizedBox(height: 14),
        Wrap(spacing: 10, runSpacing: 10, children: [
          PrimaryButton(key: const ValueKey('balancePaisaMila'), expand: false, big: true, color: BC.money, icon: Icons.check_circle_rounded,
              label: l.mPaisaMila, busy: busy, onPressed: () => onAnswer(true)),
          if (!reported)
            SecondaryButton(key: const ValueKey('balanceNahiMila'), expand: false, color: BC.danger, icon: Icons.report_gmailerrorred_rounded,
                label: l.mNahiMila, onPressed: busy ? null : () => _nahi(context)),
        ]),
      ]),
    );
  }
}

/// Worker job detail / quote screen: "You get 100% = ₹100: ₹25 from BuildCrew after you confirm payment + ₹75 directly
/// from the customer" (+ the visit bonus line: "+ up to ₹20 visit bonus (depends on your rating)", or once the job is
/// rated "Visit bonus: 4★ → ₹16 of ₹20"). Without a [price] (before quoting) it explains the split in percent.
class WorkerSplitBanner extends StatelessWidget {
  const WorkerSplitBanner({super.key, this.price, this.advancePct = MoneyRules.advancePct, this.visitBonus = 0, this.bonusStars, this.bonusMax});
  final num? price;
  final int advancePct;

  /// The MAX visit bonus (before the rating), or the fixed amount once [bonusStars] is known.
  final num visitBonus;
  final num? bonusStars;
  final num? bonusMax;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final p = price;
    final adv = p == null ? null : MoneyRules.inr(MoneyRules.advanceOf(MoneyRules.paise(p), advancePct));
    return Container(
      key: const ValueKey('workerSplit'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(color: BC.moneySoft, borderRadius: BorderRadius.circular(BC.r), border: Border.all(color: BC.money.withValues(alpha: 0.3))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.verified_rounded, color: BC.money, size: 26),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(p == null ? l.mYouGet100Sub : l.p3YouGetTitle(inr(p)), style: context.tt.titleMedium!.copyWith(color: BC.money, fontWeight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(p == null || adv == null ? l.p3YouGetPct('$advancePct') : l.p3YouGetSub(inr(adv), inr(p - adv)),
                style: context.tt.bodyMedium!.copyWith(color: BC.ink, height: 1.35)),
            if (visitBonus > 0) ...[
              const SizedBox(height: 4),
              Text(bonusStars == null ? l.p3VisitBonusPlus(inr(visitBonus)) : l.p3BonusStarsLine(starsLabel(bonusStars!), inr(visitBonus), inr(bonusMax ?? visitBonus)),
                  key: const ValueKey('visitBonusPlus'), style: context.tt.bodyMedium!.copyWith(color: BC.money, fontWeight: FontWeight.w700)),
            ],
          ]),
        ),
      ]),
    );
  }
}

/// Worker: "Add your UPI ID — customers pay most of your money straight to your UPI".
class AddUpiNudge extends StatelessWidget {
  const AddUpiNudge({super.key, required this.state, this.onSaved});
  final AppState state;
  final VoidCallback? onSaved;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return InfoBanner(
      key: const ValueKey('addUpiNudge'),
      icon: Icons.account_balance_wallet_rounded,
      color: BC.pendingInk,
      text: '${l.p3AddUpiTitle}. ${l.p3AddUpiSub}',
      onTap: () async {
        final ok = await showUpiIdSheet(context, state);
        if (ok) onSaved?.call();
      },
    );
  }
}

/// Bottom sheet with the UPI ID field. True when saved.
Future<bool> showUpiIdSheet(BuildContext context, AppState state, {String? initial}) async {
  final r = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(c).bottom),
      child: SingleChildScrollView(child: WorkerUpiCard(state: state, initial: initial, onSaved: () => Navigator.pop(c, true))),
    ),
  );
  return r == true;
}

/// Worker Profile: UPI ID for direct payments (and BuildCrew payouts). Validated as name@bank before it is sent.
class WorkerUpiCard extends StatefulWidget {
  const WorkerUpiCard({super.key, required this.state, this.initial, this.onSaved});
  final AppState state;
  final String? initial;
  final VoidCallback? onSaved;
  @override
  State<WorkerUpiCard> createState() => _WorkerUpiCardState();
}

class _WorkerUpiCardState extends State<WorkerUpiCard> {
  late final _c = TextEditingController(text: widget.initial ?? '');
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l = L.of(context);
    final v = _c.text.trim();
    if (v.isNotEmpty && !MoneyRules.validVpa(v)) {
      setState(() => _error = l.p3UpiInvalid);
      return;
    }
    setState(() => _busy = true);
    try {
      final r = await widget.state.api.setWorkerUpi(v);
      if (!mounted) return;
      _c.text = (r['upi_id'] as String?) ?? '';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l.p3UpiSaved), backgroundColor: BC.money));
      widget.onSaved?.call();
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return AppCard(
      key: const ValueKey('workerUpiCard'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const IconBadge(Icons.account_balance_wallet_rounded, color: BC.money, size: 40),
          const SizedBox(width: 10),
          Expanded(child: Text(l.p3UpiCardTitle, style: context.tt.titleMedium)),
        ]),
        const SizedBox(height: 6),
        Text(l.p3UpiCardHelp, style: context.tt.bodyMedium!.copyWith(color: BC.inkSoft, height: 1.35)),
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('upiIdField'),
          controller: _c,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          maxLength: 80,
          decoration: InputDecoration(labelText: l.p3UpiIdLabel, hintText: 'name@bank', counterText: '', errorText: _error, errorMaxLines: 2),
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
        ),
        const SizedBox(height: 10),
        PrimaryButton(key: const ValueKey('saveUpiBtn'), color: BC.money, icon: Icons.save_outlined, label: l.mSave, busy: _busy, onPressed: _save),
      ]),
    );
  }
}

String _bonusStatus(L l, String? s) => switch (s) {
      'earned' => l.p3BonusStEarned,
      'forfeited' => l.p3BonusStForfeited,
      'paid' => l.p3BonusStPaid,
      _ => l.p3BonusStPending,
    };

String _bonusReason(L l, String? r) => switch (r) {
      'refix' => l.p3ReasonRefix,
      'no_show' => l.p3ReasonNoShow,
      'worker_cancelled' => l.p3ReasonCancel,
      _ => l.p3ReasonDispute,
    };

/// 4 -> '4', 4.5 -> '4.5', 4.25 -> '4.25' (stars on the visit bonus rows).
String starsLabel(num s) => s == s.roundToDouble() ? s.round().toString() : s.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '');

/// One visit bonus row's rating line: "4★ → ₹16 of ₹20" | "Not rated → ₹20 of ₹20" | "You came, customer cancelled → full ₹20" |
/// "Waiting for rating · up to ₹20". Null for flat (pre-v1.1.1) rows and forfeited / old-server rows without the fields.
String? bonusRatingLine(L l, Json j) {
  final max = (j['max_inr'] as num?) ?? (j['amount_inr'] as num?) ?? 0;
  final amount = (j['amount_inr'] as num?) ?? 0;
  if (!j.containsKey('basis')) return null;
  return switch (j['basis']) {
    'rating' => l.p3BonusStarsRow(starsLabel((j['stars'] as num?) ?? 0), inr(amount), inr(max)),
    'auto' => l.p3BonusAutoRow(inr(amount), inr(max)),
    'cancel' => l.p3BonusCancelRow(inr(amount)),
    null when j['status'] == 'pending' || j['status'] == 'earned' => l.p3BonusPendingRating(inr(max)),
    _ => null,
  };
}

String _payDay(String? iso) {
  final d = DateTime.tryParse(iso ?? '');
  return d == null ? (iso ?? '') : fmtDate('d MMM', d);
}

/// Worker earnings: "Visit bonus this month: ₹60 (2 jobs) — paid on 1 Jan if there is no re-fix or complaint", the jobs
/// with their status and the past monthly payouts. [compact]: just the headline (home / profile).
class VisitBonusCard extends StatelessWidget {
  const VisitBonusCard({super.key, required this.bonus, this.compact = false});
  final Json bonus;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final amount = (bonus['this_month_inr'] as num?) ?? 0;
    final n = ((bonus['this_month_jobs'] as num?) ?? 0).toInt();
    final pending = (bonus['pending_inr'] as num?) ?? 0;
    final pendingN = ((bonus['pending_jobs'] as num?) ?? 0).toInt();
    final awaiting = (bonus['awaiting_rating_up_to_inr'] as num?) ?? 0;
    final awaitingN = ((bonus['awaiting_rating_jobs'] as num?) ?? 0).toInt();
    final maxPer = (bonus['max_per_job_inr'] as num?) ?? MoneyRules.inr(MoneyRules.visitBonus(null));
    final payOn = _payDay(bonus['pay_on'] as String?);
    final jobs = ((bonus['jobs'] as List?) ?? const []).cast<Json>();
    final payouts = ((bonus['payouts'] as List?) ?? const []).cast<Json>();
    final head = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(l.p3BonusThisMonth(inr(amount), n), style: context.tt.titleMedium!.copyWith(color: BC.money, fontWeight: FontWeight.w800, height: 1.3)),
      const SizedBox(height: 2),
      Text(l.p3BonusPaidOn(payOn), style: context.tt.bodyMedium!.copyWith(color: BC.inkSoft, height: 1.3)),
      if (pending > 0) ...[
        const SizedBox(height: 2),
        Text(l.p3BonusWaiting(inr(pending), pendingN), style: context.tt.bodyMedium!.copyWith(color: BC.pendingInk, height: 1.3)),
      ],
      if (awaitingN > 0) ...[
        const SizedBox(height: 2),
        Text(l.p3BonusAwaiting(inr(awaiting), awaitingN), key: const ValueKey('bonusAwaitingRating'),
            style: context.tt.bodyMedium!.copyWith(color: BC.pendingInk, height: 1.3)),
      ],
      const SizedBox(height: 4),
      Row(key: const ValueKey('bonusGet5'), crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.star_rounded, color: BC.money, size: 18),
        const SizedBox(width: 4),
        Expanded(child: Text(l.p3BonusGet5(inr(maxPer)), style: context.tt.bodyMedium!.copyWith(color: BC.money, fontWeight: FontWeight.w700, height: 1.3))),
      ]),
    ]);
    if (compact) {
      return Row(key: const ValueKey('visitBonusLine'), crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.card_giftcard_rounded, color: BC.money, size: 24),
        const SizedBox(width: 10),
        Expanded(child: head),
      ]);
    }
    return AppCard(
      key: const ValueKey('visitBonusCard'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const IconBadge(Icons.card_giftcard_rounded, color: BC.money, size: 40),
          const SizedBox(width: 10),
          Expanded(child: Text(l.p3BonusTitle, style: context.tt.titleLarge)),
          InfoTip(title: l.p3BonusTitle, text: l.p3BonusInfo(inr(maxPer))),
        ]),
        const SizedBox(height: 10),
        head,
        if (jobs.isEmpty) ...[
          const SizedBox(height: 10),
          Text(l.p3BonusEmpty(inr(maxPer)), style: context.tt.bodyMedium!.copyWith(color: BC.inkSoft)),
        ],
        for (final j in jobs.take(8)) ...[
          const Divider(height: 18),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${j['locality'] ?? ''}${(j['customer_name'] as String?)?.isNotEmpty == true ? ' · ${j['customer_name']}' : ''}',
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                Text(_payDay(j['date'] as String?), style: BC.caption),
                if (bonusRatingLine(l, j) case final line?)
                  Text(line, style: context.tt.bodyMedium!.copyWith(color: j['basis'] == null ? BC.pendingInk : BC.money, fontWeight: FontWeight.w600, height: 1.3)),
              ]),
            ),
            const SizedBox(width: 8),
            Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(j.containsKey('basis') && j['basis'] == null && j['status'] != 'forfeited'
                      ? l.p3BonusUpTo(inr((j['max_inr'] as num?) ?? (j['amount_inr'] as num?) ?? 0))
                      : inr((j['amount_inr'] as num?) ?? 0),
                  style: const TextStyle(fontWeight: FontWeight.w700, fontFeatures: BC.tabular)),
              StatusPill(
                label: j['status'] == 'forfeited' ? '${_bonusStatus(l, j['status'] as String?)} · ${_bonusReason(l, j['reason'] as String?)}' : _bonusStatus(l, j['status'] as String?),
                color: switch (j['status']) { 'earned' || 'paid' => BC.money, 'forfeited' => BC.danger, _ => BC.pendingInk },
                bg: switch (j['status']) { 'earned' || 'paid' => BC.moneySoft, 'forfeited' => BC.danger.withValues(alpha: 0.1), _ => BC.pendingSoft },
              ),
            ]),
          ]),
        ],
        if (payouts.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(l.p3BonusPayouts, style: context.tt.titleSmall),
          for (final p in payouts)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(children: [
                Expanded(
                    child: Text(l.p3BonusPayoutRow(monthYear('${p['month']}-01') ?? '${p['month']}', ((p['jobs'] as num?) ?? 0).toInt()),
                        style: context.tt.bodyMedium)),
                Text(inr((p['amount_inr'] as num?) ?? 0), style: const TextStyle(fontWeight: FontWeight.w700, fontFeatures: BC.tabular)),
              ]),
            ),
        ],
      ]),
    );
  }
}
