import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:razorpay_flutter/razorpay_flutter.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/media.dart' show inr;
import '../../widgets/schedule.dart' show humanDateTime;

/// Contractor's prepaid FEE wallet (cash-wage team sites). Wages never pass through it: only BuildCrew's fees (+GST)
/// are taken - the hire fee when a worker is confirmed, then a day fee at each later check-in. Top up by UPI
/// (Razorpay Checkout with live keys; instant in demo / test mode). Balance, chips (₹500 / ₹1000 / ₹2000 + other), ledger.
class FeeWalletScreen extends StatefulWidget {
  const FeeWalletScreen({super.key, required this.state, this.initial});
  final AppState state;

  /// Screenshot tests / previews: show this wallet without loading.
  final Json? initial;
  @override
  State<FeeWalletScreen> createState() => _FeeWalletScreenState();
}

class _FeeWalletScreenState extends State<FeeWalletScreen> {
  Json? _w;
  Object? _error;
  int _amount = 500;
  bool _custom = false, _busy = false;
  final _other = TextEditingController();
  Razorpay? _rzp;
  String? _order;

  @override
  void initState() {
    super.initState();
    _w = widget.initial;
    if (_w == null) _load();
  }

  @override
  void dispose() {
    _other.dispose();
    _rzp?.clear();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final w = await widget.state.api.feeWallet();
      if (mounted) {
        setState(() {
          _w = w;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  int get _chosen => _custom ? (int.tryParse(_other.text.trim()) ?? 0) : _amount;

  Future<void> _topup() async {
    final amount = _chosen;
    if (amount <= 0 || _busy) return;
    setState(() => _busy = true);
    try {
      final r = await widget.state.api.topupWallet(amount);
      if (!mounted) return;
      if (r['provider'] == 'razorpay' && r['order_id'] != null) {
        _openCheckout(r);
        return;
      }
      HapticFeedback.mediumImpact();
      setState(() {
        _w = r;
        _busy = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        showError(context, e);
      }
    }
  }

  void _openCheckout(Json co) {
    final rzp = _rzp ??= (Razorpay()
      ..on(Razorpay.EVENT_PAYMENT_SUCCESS, _onSuccess)
      ..on(Razorpay.EVENT_PAYMENT_ERROR, (PaymentFailureResponse _) {
        if (mounted) setState(() => _busy = false);
      }));
    _order = co['order_id'] as String?;
    try {
      rzp.open({
        'key': co['key_id'], 'order_id': co['order_id'], 'amount': co['amount'], 'currency': co['currency'] ?? 'INR', 'name': 'BuildCrew',
        'description': co['description'] ?? 'Fee wallet top-up', 'theme': {'color': '#EA580C'},
      });
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        showError(context, e);
      }
    }
  }

  Future<void> _onSuccess(PaymentSuccessResponse r) async {
    try {
      final w = await widget.state.api.topupWalletVerify(orderId: r.orderId ?? _order ?? '', paymentId: r.paymentId ?? '', signature: r.signature ?? '');
      if (mounted) setState(() => _w = w);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final w = _w;
    return Scaffold(
      appBar: AppBar(title: Text(l.mFeeWallet)),
      body: w == null
          ? (_error != null
              ? EmptyState(icon: Icons.cloud_off_rounded, text: errorText(l, _error!), actions: [PrimaryButton(expand: false, icon: Icons.refresh_rounded, label: l.retry, onPressed: _load)])
              : const SkeletonList(count: 3))
          : RefreshIndicator(color: BC.brand, onRefresh: _load, child: _body(l, w)),
    );
  }

  Widget _body(L l, Json w) {
    final chips = ((w['chips_inr'] as List?) ?? const [500, 1000, 2000]).map((e) => (e as num).toInt()).toList();
    final items = ((w['items'] as List?) ?? const []).cast<Map>();
    return ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
      Container(
        key: const ValueKey('walletBalance'),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(color: BC.ink, borderRadius: BorderRadius.circular(BC.rLg)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(l.mWalletBalance, style: const TextStyle(color: Colors.white70, fontSize: 15, fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          MoneyText((w['balance_inr'] as num?) ?? 0, size: MoneySize.xl, color: Colors.white),
        ]),
      ),
      const SizedBox(height: 12),
      InfoBanner(icon: Icons.info_outline_rounded, color: BC.info, text: l.mWalletExplain),
      SectionHeader(l.mTopUpTitle, padding: const EdgeInsets.fromLTRB(2, 18, 2, 8)),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final c in chips)
          ChoiceChip(
            key: ValueKey('topup-$c'),
            label: Text(inr(c)),
            selected: !_custom && _amount == c,
            onSelected: (_) => setState(() {
              _amount = c;
              _custom = false;
            }),
          ),
        ChoiceChip(key: const ValueKey('topup-other'), label: Text(l.mTopUpOther), selected: _custom, onSelected: (_) => setState(() => _custom = true)),
      ]),
      if (_custom) ...[
        const SizedBox(height: 10),
        TextField(
          controller: _other,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(6)],
          decoration: InputDecoration(labelText: l.mTopUpOther, prefixText: '₹ '),
          onChanged: (_) => setState(() {}),
        ),
      ],
      const SizedBox(height: 12),
      PrimaryButton(key: const ValueKey('topupBtn'), busy: _busy, icon: Icons.add_card_rounded, label: l.mTopUpAmount(inr(_chosen)),
          onPressed: _chosen > 0 ? _topup : null),
      SectionHeader(l.mLedgerTitle, padding: const EdgeInsets.fromLTRB(2, 20, 2, 8)),
      if (items.isEmpty) Text(l.mLedgerEmpty, style: BC.subtle),
      for (final t in items) ...[_LedgerRow(t: t.cast<String, dynamic>()), const SizedBox(height: 8)],
    ]);
  }
}

class _LedgerRow extends StatelessWidget {
  const _LedgerRow({required this.t});
  final Json t;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final kind = t['kind'] as String? ?? '';
    final amount = (t['amount_inr'] as num?) ?? 0;
    final waived = kind != 'topup' && amount == 0 && ((t['offer_inr'] as num?) ?? 0) > 0;
    final title = switch (kind) { 'topup' => l.mLedgerTopup, 'hire_fee' => l.mLedgerHireFee, _ => l.mLedgerDayFee };
    final sub = kind == 'topup'
        ? humanDateTime(l, t['at'] as String?)
        : (waived ? l.mLedgerWaived : l.mFeePlusGst(inr((t['fee_inr'] as num?) ?? 0), inr((t['gst_inr'] as num?) ?? 0)));
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(children: [
        IconBadge(kind == 'topup' ? Icons.add_rounded : Icons.receipt_long_rounded, color: kind == 'topup' ? BC.money : BC.brandDark, size: 38),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
            if (sub != null) Text(sub, style: BC.subtle),
            if (kind != 'topup' && t['day'] != null) Text('${t['day']}', style: BC.caption),
          ]),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: MoneyText(amount.abs(), size: MoneySize.m, color: kind == 'topup' ? BC.money : BC.ink, alignment: AlignmentDirectional.centerEnd),
        ),
      ]),
    );
  }
}

/// Team site, contractor: "How will you pay the workers?" - BuildCrew UPI (escrow) or cash myself (fees from the wallet).
class WageModeChooser extends StatelessWidget {
  const WageModeChooser({super.key, required this.team, required this.cityFeeInr, required this.dayFeeInr, required this.onChoose, this.busy = false});
  final Json team;
  final num cityFeeInr, dayFeeInr;
  final Future<void> Function(String mode) onChoose;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final mode = (team['wage_mode'] as String?) ?? 'escrow';
    final canChange = team['can_choose_cash'] == true;
    final blocked = team['cash_blocked'] == true;
    Widget option(String id, IconData icon, String title, String sub, {bool enabled = true}) {
      final on = mode == id;
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: on ? BC.brandSoft : Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(BC.r), side: BorderSide(color: on ? BC.brand : BC.line, width: on ? 2 : 1.2)),
          child: InkWell(
            key: ValueKey('wageMode-$id'),
            borderRadius: BorderRadius.circular(BC.r),
            onTap: (busy || on || !enabled || !canChange) ? null : () => onChoose(id),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(icon, size: 28, color: on ? BC.brandDark : BC.inkSoft),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    const SizedBox(height: 2),
                    Text(sub, style: const TextStyle(color: BC.inkSoft, fontSize: 14, height: 1.3)),
                  ]),
                ),
                const SizedBox(width: 8),
                Icon(on ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded, color: on ? BC.brand : BC.inkFaint),
              ]),
            ),
          ),
        ),
      );
    }

    return Column(key: const ValueKey('wageModeChooser'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(l.mPayWorkersHow, style: context.tt.titleMedium),
      const SizedBox(height: 8),
      option('escrow', Icons.account_balance_rounded, l.mPayViaApp, l.mPayViaAppSub),
      option('cash', Icons.payments_outlined, l.mPayCash, l.mPayCashSub(inr(cityFeeInr), inr(dayFeeInr)), enabled: !blocked),
      if (blocked) InfoBanner(icon: Icons.block_rounded, color: BC.danger, text: l.mCashBlocked),
    ]);
  }
}

/// Cash site: fee wallet balance + Top up (opens [FeeWalletScreen]).
class WalletSummaryCard extends StatelessWidget {
  const WalletSummaryCard({super.key, required this.balanceInr, required this.onOpen, this.hireFee});
  final num balanceInr;
  final Json? hireFee;
  final VoidCallback onOpen;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final total = (hireFee?['total_inr'] as num?) ?? 0;
    return AppCard(
      key: const ValueKey('walletSummary'),
      onTap: onOpen,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const IconBadge(Icons.account_balance_wallet_rounded, color: BC.brandDark),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(l.mFeeWallet, style: context.tt.titleMedium),
              MoneyText(balanceInr, size: MoneySize.l),
            ]),
          ),
        ]),
        if (hireFee != null) ...[
          const SizedBox(height: 6),
          Text(hireFee!['offer_code'] == 'contractor_trial' ? l.mOfferTrial : l.mHireFeeLine(inr(total)), style: BC.subtle),
        ],
        const SizedBox(height: 10),
        SecondaryButton(key: const ValueKey('walletTopupBtn'), icon: Icons.add_card_rounded, label: l.mTopUp, onPressed: onOpen),
      ]),
    );
  }
}
