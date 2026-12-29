import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/api.dart';
import '../core/app_state.dart';
import '../core/money.dart';
import '../core/theme.dart';
import '../l10n/gen/app_localizations.dart';
import 'common.dart';
import 'media.dart' show inr;

/// Money v2 building blocks (worker keeps 100%, GST shown separately, offers, cash wages, insurance).
/// Every widget wraps its text (no fixed-width rows of text) so it survives 320 dp and 1.5x text.

/// "Price locked 🔒 — can't be changed at site" under an accepted quote (customer and worker side).
class PriceLockedLine extends StatelessWidget {
  const PriceLockedLine({super.key});
  @override
  Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.lock_rounded, size: 18, color: BC.money),
        const SizedBox(width: 6),
        Expanded(
          child: Text(L.of(context).mPriceLocked,
              style: context.tt.labelLarge!.copyWith(color: BC.money, fontWeight: FontWeight.w700, height: 1.3)),
        ),
      ]);
}

/// "You get 100% — ₹X": BuildCrew takes no commission from the worker.
class YouGet100Banner extends StatelessWidget {
  const YouGet100Banner({super.key, required this.amount});
  final num amount;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Container(
      key: const ValueKey('youGet100'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(color: BC.moneySoft, borderRadius: BorderRadius.circular(BC.r), border: Border.all(color: BC.money.withValues(alpha: 0.3))),
      child: Row(children: [
        const Icon(Icons.verified_rounded, color: BC.money, size: 26),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l.mYouGet100(inr(amount)), style: context.tt.titleMedium!.copyWith(color: BC.money, fontWeight: FontWeight.w800)),
            const SizedBox(height: 2),
            Text(l.mYouGet100Sub, style: context.tt.bodyMedium!.copyWith(color: BC.inkSoft)),
          ]),
        ),
      ]),
    );
  }
}

/// Small tags on job cards: "Cash payment", "Pays digitally ✓", "Insured job 🛡". Render nothing when false.
class MoneyTags extends StatelessWidget {
  const MoneyTags({super.key, this.cash = false, this.paysDigitally = false, this.insured = false});
  final bool cash, paysDigitally, insured;

  static bool any(Json j) => j['cash_payment'] == true || j['pays_digitally'] == true || j['insured'] == true;

  factory MoneyTags.of(Json j) =>
      MoneyTags(cash: j['cash_payment'] == true || j['wage_mode'] == 'cash', paysDigitally: j['pays_digitally'] == true, insured: j['insured'] == true);

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    if (!cash && !paysDigitally && !insured) return const SizedBox.shrink();
    return Wrap(spacing: 6, runSpacing: 6, children: [
      if (cash) StatusPill(label: l.mCashTag, color: BC.pendingInk, bg: BC.pendingSoft, icon: Icons.payments_outlined),
      if (paysDigitally) StatusPill(label: l.mPaysDigitally, color: BC.money, bg: BC.moneySoft, icon: Icons.account_balance_rounded),
      if (insured) StatusPill(label: l.mInsuredJob, color: BC.info, bg: BC.infoSoft, icon: Icons.health_and_safety_outlined),
    ]);
  }
}

/// Customer Home: "First booking: no platform fee" until it is used (and the contractor trial).
class OfferBanner extends StatelessWidget {
  const OfferBanner({super.key, required this.offers});
  final Json? offers;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final o = offers;
    if (o == null) return const SizedBox.shrink();
    final trialUntil = DateTime.tryParse('${o['contractor_trial_until'] ?? ''}')?.toLocal();
    if (o['contractor_trial_active'] == true && trialUntil != null) {
      return InfoBanner(
          key: const ValueKey('trialBanner'), icon: Icons.local_offer_rounded, color: BC.money,
          text: l.mTrialBanner('${trialUntil.day}/${trialUntil.month}'));
    }
    if (o['first_booking'] != true) return const SizedBox.shrink();
    return InfoBanner(
      key: const ValueKey('firstBookingBanner'),
      icon: Icons.local_offer_rounded,
      color: BC.money,
      text: '${l.mFirstBookingBanner}. ${l.mFirstBookingSub(inr((o['first_booking_cap_inr'] as num?) ?? 50))}',
    );
  }
}

/// Loads the customer's offers once and shows [OfferBanner] (nothing while loading or on error).
class OfferBannerLoader extends StatefulWidget {
  const OfferBannerLoader({super.key, required this.state, this.bottomGap = 12});
  final AppState state;
  final double bottomGap;
  @override
  State<OfferBannerLoader> createState() => _OfferBannerLoaderState();
}

class _OfferBannerLoaderState extends State<OfferBannerLoader> {
  Json? _offers;

  @override
  void initState() {
    super.initState();
    widget.state.api.customerOffers().then((o) {
      if (mounted) setState(() => _offers = o);
    }, onError: (Object _) {});
  }

  @override
  Widget build(BuildContext context) {
    final o = _offers;
    if (o == null || (o['first_booking'] != true && o['contractor_trial_active'] != true)) return const SizedBox.shrink();
    return Padding(padding: EdgeInsets.only(bottom: widget.bottomGap), child: OfferBanner(offers: o));
  }
}

/// One fee line: label on the left, amount on the right; both wrap / shrink instead of overflowing.
class FeeLine extends StatelessWidget {
  const FeeLine(this.label, this.amount, {super.key, this.negative = false, this.bold = false, this.color = BC.ink, this.sub});
  final String label;
  final num amount;
  final bool negative, bold;
  final Color color;
  final String? sub;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(label, style: TextStyle(color: color.withValues(alpha: bold ? 1 : 0.8), fontSize: 15, fontWeight: bold ? FontWeight.w700 : FontWeight.w500)),
              if (sub != null) Text(sub!, style: TextStyle(color: color.withValues(alpha: 0.7), fontSize: 13)),
            ]),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text('${negative ? '- ' : ''}${inr(amount)}',
                  style: TextStyle(color: negative ? (color == BC.ink ? BC.money : const Color(0xFF86EFAC)) : color, fontSize: 15,
                      fontWeight: FontWeight.w700, fontFeatures: BC.tabular)),
            ),
          ),
        ]),
      );
}

String offerLabel(L l, String? code) => switch (code) {
      'first_booking' => l.mOfferFirst,
      'second_booking' => l.mOfferSecond,
      'contractor_trial' => l.mOfferTrial,
      _ => l.mOfferFirst,
    };

/// The money lines of one payment view (`payment_view` from the server / demo), in bill order. [card] adds the card charge.
List<Widget> feeLines(L l, Json p, {required bool card, Color color = BC.ink}) {
  num n(String k) => (p[k] as num?) ?? 0;
  final labour = (p['labour_inr'] as num?) ?? n('worker_payout_inr');
  final base = (p['base_fee_inr'] as num?) ?? n('platform_fee_inr');
  final cardCharge = card ? (n('card_charge_inr') > 0 ? n('card_charge_inr') : n('card_charge_if_card_inr')) : 0;
  if (p['scheme'] == 'advance') {
    // payment v3 (homeowner job): only the advance goes through BuildCrew; the balance is paid directly (PayLaterBox)
    return [
      FeeLine(l.p3AdvanceLine('${(p['advance_pct'] as num?)?.toInt() ?? 25}'), n('advance_inr'), color: color),
      if (n('labour_gst_inr') > 0) FeeLine(l.mGovtGstOnWork(MoneyRules.labourGstRateOf(p)), n('labour_gst_inr'), color: color),
      FeeLine(l.p3VisitingFee, n('visiting_fee_inr'), color: color),
      FeeLine(l.mPlatformFee, base, color: color),
      if (n('offer_discount_inr') > 0) FeeLine(offerLabel(l, p['offer_code'] as String?), n('offer_discount_inr'), negative: true, color: color),
      if (n('fee_gst_inr') > 0) FeeLine(l.p3FeesGst, n('fee_gst_inr'), color: color),
      if (n('urgent_fee_inr') > 0) FeeLine(l.f1UrgentFeeLabel, n('urgent_fee_inr'), color: color),
      if (n('referral_discount_inr') > 0) FeeLine(l.f2ReferralDiscount, n('referral_discount_inr'), negative: true, color: color),
      if (cardCharge > 0) FeeLine(l.mPaymentCharges, cardCharge, color: color),
    ];
  }
  return [
    FeeLine(l.mWorkerPrice, labour, color: color),
    if (n('labour_gst_inr') > 0) FeeLine(l.mGovtGstOnWork(MoneyRules.labourGstRateOf(p)), n('labour_gst_inr'), color: color),
    FeeLine(l.mPlatformFee, base, color: color),
    if (n('offer_discount_inr') > 0) FeeLine(offerLabel(l, p['offer_code'] as String?), n('offer_discount_inr'), negative: true, color: color),
    if (n('fee_gst_inr') > 0) FeeLine(l.mFeeGst, n('fee_gst_inr'), color: color),
    if (n('urgent_fee_inr') > 0) FeeLine(l.f1UrgentFeeLabel, n('urgent_fee_inr'), color: color),
    if (n('referral_discount_inr') > 0) FeeLine(l.f2ReferralDiscount, n('referral_discount_inr'), negative: true, color: color),
    if (cardCharge > 0) FeeLine(l.mPaymentCharges, cardCharge, color: color),
  ];
}

/// Total for a payment view: the UPI total (no extra charge) or + the card charge.
num payTotal(Json p, {required bool card}) {
  final upi = (p['upi_total_inr'] as num?) ?? (((p['amount_inr'] as num?) ?? 0) - ((p['card_charge_inr'] as num?) ?? 0));
  return card ? upi + ((p['card_charge_if_card_inr'] as num?) ?? 0) : upi;
}

/// Cash site, worker: "Did you get paid ₹X for <day>?" with two big buttons. [confirm] = `{day, amount_inr, status}`.
class PaisaMilaPrompt extends StatelessWidget {
  const PaisaMilaPrompt({super.key, required this.confirm, required this.onAnswer, this.busy = false});
  final Json confirm;
  final Future<void> Function(bool paid) onAnswer;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final day = DateTime.tryParse('${confirm['day']}');
    final dayText = day == null ? '${confirm['day']}' : '${day.day}/${day.month}';
    final reported = confirm['status'] == 'not_paid';
    return AppCard(
      key: ValueKey('paisa-${confirm['day']}'),
      color: reported ? BC.pendingSoft : BC.card,
      borderColor: reported ? BC.pending.withValues(alpha: 0.5) : BC.line,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(l.mPaisaQuestion(inr((confirm['amount_inr'] as num?) ?? 0), dayText), style: context.tt.titleMedium!.copyWith(fontWeight: FontWeight.w700)),
        if (reported) ...[
          const SizedBox(height: 6),
          Text(l.mReportedUnpaid, style: context.tt.bodyMedium!.copyWith(color: BC.pendingInk, fontWeight: FontWeight.w600)),
        ],
        const SizedBox(height: 12),
        Wrap(spacing: 10, runSpacing: 10, children: [
          PrimaryButton(key: ValueKey('paisaMila-${confirm['day']}'), expand: false, big: true, color: BC.money, icon: Icons.check_circle_rounded,
              label: l.mPaisaMila, busy: busy, onPressed: () => onAnswer(true)),
          if (!reported)
            SecondaryButton(key: ValueKey('nahiMila-${confirm['day']}'), expand: false, color: BC.danger, icon: Icons.report_gmailerrorred_rounded,
                label: l.mNahiMila, onPressed: () => onAnswer(false)),
        ]),
      ]),
    );
  }
}

/// Worker Profile: "Insurance" section. [insurance] = `{enabled, partner_live, cover_inr, support_phone, pmsby_premium_inr, insured_days}`.
class InsuranceSection extends StatelessWidget {
  const InsuranceSection({super.key, required this.insurance});
  final Json insurance;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    if (insurance['enabled'] == false) return const SizedBox.shrink();
    final phone = (insurance['support_phone'] as String?) ?? '+917973493558';
    Widget bullet(IconData icon, String t) => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: 20, color: BC.info),
            const SizedBox(width: 8),
            Expanded(child: Text(t, style: context.tt.bodyMedium!.copyWith(height: 1.35))),
          ]),
        );
    return AppCard(
      key: const ValueKey('insuranceSection'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const IconBadge(Icons.health_and_safety_rounded, color: BC.info),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(l.mInsuranceTitle, style: context.tt.titleLarge),
              Text(l.mInsuranceCover(inr((insurance['cover_inr'] as num?) ?? 200000)),
                  style: context.tt.bodyLarge!.copyWith(color: BC.info, fontWeight: FontWeight.w700)),
            ]),
          ),
        ]),
        if (insurance['partner_live'] != true) ...[
          const SizedBox(height: 10),
          StatusPill(label: l.mInsurancePending, color: BC.pendingInk, bg: BC.pendingSoft, icon: Icons.hourglass_top_rounded),
        ],
        bullet(Icons.how_to_reg_rounded, l.mInsuranceOnlyCheckin),
        bullet(Icons.event_available_rounded, l.mInsuredDays(((insurance['insured_days'] as num?) ?? 0).toInt())),
        bullet(Icons.call_rounded, l.mInsuranceClaim(phone)),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          SecondaryButton(expand: false, compact: true, icon: Icons.call_rounded, label: phone, onPressed: () => launchUrl(Uri.parse('tel:$phone'))),
          SecondaryButton(expand: false, compact: true, icon: Icons.chat_rounded, label: 'WhatsApp',
              onPressed: () => launchUrl(Uri.parse('https://wa.me/${phone.replaceAll(RegExp(r'\D'), '')}'), mode: LaunchMode.externalApplication)),
        ]),
        const SizedBox(height: 10),
        InfoBanner(icon: Icons.lightbulb_outline_rounded, color: BC.money, text: l.mPmsbyTip(inr((insurance['pmsby_premium_inr'] as num?) ?? 20))),
      ]),
    );
  }
}

/// Worker Profile: optional GSTIN. With a valid one, BuildCrew adds no "Govt GST on work".
class WorkerGstinCard extends StatefulWidget {
  const WorkerGstinCard({super.key, required this.state, this.initial});
  final AppState state;
  final String? initial;
  @override
  State<WorkerGstinCard> createState() => _WorkerGstinCardState();
}

class _WorkerGstinCardState extends State<WorkerGstinCard> {
  late final _c = TextEditingController(text: widget.initial ?? '');

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final l = L.of(context);
    try {
      final r = await widget.state.api.setWorkerGstin(_c.text.trim());
      if (!mounted) return;
      _c.text = (r['gstin'] as String?) ?? '';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l.mSaved), backgroundColor: BC.money));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return AppCard(
      key: const ValueKey('workerGstinCard'),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(l.mWorkerGstinTitle, style: context.tt.titleMedium),
        const SizedBox(height: 4),
        Text(l.mWorkerGstinHelp, style: context.tt.bodyMedium!.copyWith(color: BC.inkSoft)),
        const SizedBox(height: 10),
        TextField(
          controller: _c,
          textCapitalization: TextCapitalization.characters,
          maxLength: 15,
          decoration: const InputDecoration(hintText: '07ABCDE1234F1Z5', counterText: ''),
        ),
        const SizedBox(height: 10),
        SecondaryButton(icon: Icons.save_outlined, label: l.mSave, onPressed: _save),
      ]),
    );
  }
}
