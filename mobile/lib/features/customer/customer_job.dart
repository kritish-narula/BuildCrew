import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/ai_summary.dart';
import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/poller.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/ai_widgets.dart';
import '../../widgets/common.dart';
import '../../widgets/fair_price.dart';
import '../../widgets/feat1_widgets.dart';
import '../../widgets/feat2_widgets.dart';
import '../../widgets/job_progress.dart';
import '../../widgets/money_widgets.dart';
import '../../core/money.dart';
import 'customer_home.dart' show customerRoute;
import '../../widgets/maps.dart';
import '../../widgets/media.dart';
import '../../widgets/schedule.dart';
import '../../widgets/trust_widgets.dart';
import '../common/chat.dart';
import '../common/completion_ui.dart';
import '../worker/assignment_screen.dart' show EscrowLine;
import '../worker/job_detail.dart' show WorkItemView;
import '../worker/worker_shell.dart' show badgeLabel, initials;
import 'payment.dart';
import 'compare_quotes.dart';
import 'edit_job.dart';
import 'post_job.dart' show hireAgain, postAgain;
import 'workers.dart';

/// C3 bid comparison → C4 tracking stepper → C5 mandatory rating → C6 escrow status.
class CustomerJobScreen extends StatefulWidget {
  const CustomerJobScreen({super.key, required this.state, required this.jobId});
  final AppState state;
  final String jobId;
  @override
  State<CustomerJobScreen> createState() => _CustomerJobScreenState();
}

class _CustomerJobScreenState extends State<CustomerJobScreen> {
  String _sort = 'best'; // best (match score) | price | rating | verified (police-verified workers first)
  Json? _job;
  Object? _error;
  late final Poller _poller;
  final _acting = ValueNotifier<bool>(false); // a button's request is in flight: no polling, no double taps
  String? _uid;
  int _seq = 0, _applied = 0; // an older response arriving late must never overwrite a newer one
  bool _lapsedDismissed = false; // "Keep job open" tapped on the urgent-lapsed banner

  AppState get state => widget.state;

  @override
  void initState() {
    super.initState();
    _uid = state.user?.id;
    state.addListener(_onState);
    _load();
    // Quiet refresh while the screen is open and the app is in the foreground: new quotes, worker moving on the
    // map, "finished". Pull-to-refresh and every action refresh immediately.
    _poller = Poller(const Duration(seconds: 3), () => _load(silent: true), enabled: () => !_acting.value)..start();
  }

  @override
  void dispose() {
    _poller.dispose();
    state.removeListener(_onState);
    _acting.dispose();
    super.dispose();
  }

  /// Another account signed in on this phone: this job belongs to the old one.
  void _onState() {
    if (mounted && state.user?.id != _uid) Navigator.of(context).maybePop();
  }

  DateTime? _shownAt; // when [_job] was last pushed into the UI

  Future<void> _load({bool silent = false}) async {
    final seq = ++_seq;
    try {
      final j = await state.api.customerJob(widget.jobId);
      if (!mounted || seq < _applied) return;
      _applied = seq;
      final fresh = _shownAt != null && DateTime.now().difference(_shownAt!) < const Duration(seconds: 20);
      if (silent && _error == null && fresh && sameData(j, _job)) return; // nothing new: no rebuild of the whole screen
      _shownAt = DateTime.now();
      setState(() {
        _job = j;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      if (e is ApiException && (e.code == 'err.not_found' || e.code == 'err.not_your_job')) {
        Navigator.of(context).maybePop(); // not this account's job (account switched mid-flow)
        return;
      }
      if (!silent && _job == null) setState(() => _error = e);
    }
  }

  /// "Edit summary": the customer's own wording wins over the AI's for every worker.
  Future<void> _editSummary(Json job, Json it) async {
    final ai = (it['ai'] as Map).cast<String, dynamic>();
    final t = await showAiEditDialog(context, AiSummary.textFor(ai, state.language ?? 'hi'));
    if (t == null || !mounted) return;
    await _saveSummary(job, it, t);
  }

  Future<void> _saveSummary(Json job, Json it, String text) async {
    try {
      await state.api.setJobSummary(job['id'] as String, it['id'] as String, text, lang: state.language ?? 'hi');
      await _load();
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _nudge(Json job) async {
    final l = L.of(context);
    try {
      await state.api.nudgeJob(job['id'] as String);
      await _load();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(backgroundColor: BC.money, content: Text(l.nudgeSent, style: const TextStyle(fontSize: 15, color: Colors.white))));
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _accept(Json job, Json bid) async {
    final l = L.of(context);
    final price = bid['price_inr'] as num;
    final fee = job['fee_inr'] as num? ?? 30;
    final uf = job['urgent'] == true ? ((job['urgent_fee_inr'] as num?) ?? 0) : 0; // urgent fee is added at payment
    final w = bid['worker'] as Json;
    // Preview of fee model v2 (the payment screen then shows the server's exact figures): BuildCrew fee minus a launch
    // offer, 18% GST on top; Govt GST on work for flagged trades.
    final offer = (job['offer_preview'] as Map?)?['amount_inr'] as num? ?? 0;
    final f = MoneyRules.compute(MoneyRules.paise(price), baseFeePaise: MoneyRules.paise(fee), offerPaise: MoneyRules.paise(offer),
        offerCode: (job['offer_preview'] as Map?)?['code'] as String?, urgentFeePaise: MoneyRules.paise(uf),
        labourGst: MoneyRules.gstOnLabour([for (final t in (job['trades'] as List? ?? const [])) '$t']));
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(l.hireName(w['name'] as String)),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          _line(l.mWorkerPrice, price),
          if (f.labourGstPaise > 0) _line(l.mGovtGstOnWork, MoneyRules.inr(f.labourGstPaise)),
          _line(l.mPlatformFee, fee),
          if (f.offerPaise > 0) _line(offerLabel(l, f.offerCode), MoneyRules.inr(f.offerPaise), minus: true),
          if (f.feeGstPaise > 0) _line(l.mFeeGst, MoneyRules.inr(f.feeGstPaise)),
          if (uf > 0) _line(l.f1UrgentFeeLabel, uf),
          const Divider(height: 24),
          _line(l.youPay, MoneyRules.inr(f.totalPaise), bold: true),
          const SizedBox(height: 14),
          InfoBanner(icon: Icons.lock_rounded, color: BC.money, text: l.escrowExplain),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(l.cancel)),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(l.continueToPay)),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = await state.api.acceptBid(job['id'] as String, bid['id'] as String);
      if (!mounted) return;
      final charged = ((r['payment'] as Map?)?['urgent_fee_inr'] as num?) ?? uf; // the server's figure wins (the window may have just ended)
      final discount = ((r['payment'] as Map?)?['referral_discount_inr'] as num?) ?? 0;
      await _openPayment(job, w['name'] as String, price, fee, urgentFee: charged, discount: discount,
          payment: (r['payment'] as Map?)?.cast<String, dynamic>());
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _openPayment(Json job, String worker, num price, num fee, {num urgentFee = 0, num discount = 0, Json? payment}) async {
    await Navigator.of(context).push(customerRoute<void>(
        builder: (_) => PaymentScreen(state: state, jobId: job['id'] as String, workerName: worker, price: price, fee: fee, urgentFee: urgentFee,
            discount: discount, payment: payment)));
    await _load();
  }

  Widget _line(String a, num amount, {bool bold = false, bool minus = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          Expanded(child: Text(a, style: TextStyle(fontSize: 16, fontWeight: bold ? FontWeight.w700 : FontWeight.w500))),
          const SizedBox(width: 8),
          if (minus) const Text('- ', style: TextStyle(color: BC.money, fontWeight: FontWeight.w700)),
          Flexible(child: MoneyText(amount, size: bold ? MoneySize.m : MoneySize.s, color: minus ? BC.money : null, alignment: AlignmentDirectional.centerEnd)),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final job = _job;
    return Scaffold(
      appBar: AppBar(title: Text(l.yourJob), actions: [
        // Always a way out to Home, however deep the customer has gone (receipt, rating, re-fix job...).
        IconButton(tooltip: l.navHome, icon: const Icon(Icons.home_outlined), onPressed: () => Navigator.of(context).popUntil((r) => r.isFirst)),
      ]),
      body: job == null
          ? (_error != null
              ? EmptyState(icon: Icons.cloud_off_rounded, text: errorText(l, _error!), actions: [PrimaryButton(expand: false, icon: Icons.refresh_rounded, label: l.retry, onPressed: _load)])
              : const SkeletonList(count: 3, itemHeight: 130))
          : RefreshIndicator(color: BC.brand, onRefresh: _load, child: _body(l, job)),
    );
  }

  /// "Today, 9 AM" / "Sat 30 Nov, Morning 8–11"; falls back to the start day for old jobs without a time.
  String? _when(L l, Json job) => scheduleText(l, job['scheduled_for'] as String?, job['time_slot'] as String?) ?? humanDate(l, job['start_date'] as String?);

  Future<void> _share(Json job) async {
    final l = L.of(context);
    final trades = (job['trades'] as List).toSet().map((t) => tradeLabel(l, t as String)).join(', ');
    await Share.share(l.cxShareJobText(trades, '${job['locality'] ?? ''}'));
  }

  Future<void> _edit(Json job) async {
    // the quotes on screen may be a few seconds old: edit what the server has now
    final fresh = await state.api.customerJob(job['id'] as String).catchError((_) => job);
    if (!mounted) return;
    if (fresh['can_edit'] != true) {
      showError(context, ApiException('err.job_not_editable', ''));
      await _load();
      return;
    }
    final saved = await Navigator.of(context).push<bool>(customerRoute<bool>(builder: (_) => EditJobScreen(state: state, job: fresh)));
    if (saved == true) await _load();
  }

  Future<void> _compare(Json job, List<Json> bids) async {
    final picked = await Navigator.of(context).push<Json>(customerRoute<Json>(builder: (_) => CompareQuotesScreen(bids: bids)));
    if (picked != null && mounted) await _accept(job, picked);
  }

  Future<void> _postAgain(Json job) async {
    final posted = await postAgain(context, state, job['id'] as String);
    if (posted == true && mounted) Navigator.of(context).popUntil((r) => r.isFirst);
  }

  Future<void> _cancelOpen(Json job) async {
    final l = L.of(context);
    if (!await askConfirm(context, l.cancelJob, l.cxCancelOpenBody, l.cancelJob, danger: true) || !mounted) return;
    try {
      await state.api.cancelJob(job['id'] as String);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Widget _body(L l, Json job) {
    final status = job['status'] as String;
    final a = job['assignment'] as Json?;
    final bids = [...(job['bids'] as List).cast<Json>()];
    bool police(Json b) => (b['worker'] as Json)['police_verified'] == true;
    num priceOf(Json b) => b['price_inr'] as num;
    int scoreOf(Json b) => (b['match_score'] as num?)?.toInt() ?? 0;
    int byPrice(Json x, Json y) => priceOf(x).compareTo(priceOf(y));
    switch (_sort) {
      case 'rating':
        // best rated first; at equal rating the police-verified worker ranks higher
        bids.sort((x, y) {
          final c = ((y['worker'] as Json)['rating'] as num).compareTo((x['worker'] as Json)['rating'] as num);
          return c != 0 ? c : (police(y) ? 1 : 0).compareTo(police(x) ? 1 : 0);
        });
      case 'verified':
        bids.sort((x, y) {
          final c = (police(y) ? 1 : 0).compareTo(police(x) ? 1 : 0);
          return c != 0 ? c : byPrice(x, y);
        });
      case 'price':
        bids.sort(byPrice);
      default: // best match first (the server marks the winner; same order here, cheaper first on a tie)
        bids.sort((x, y) {
          final c = scoreOf(y).compareTo(scoreOf(x));
          return c != 0 ? c : byPrice(x, y);
        });
    }
    // quotes that can still be accepted (compare view)
    final openBids = [for (final b in bids) if (b['status'] == 'pending' && b['expired'] != true) b];
    num? minPrice;
    for (final b in bids) {
      if (minPrice == null || priceOf(b) < minPrice) minPrice = priceOf(b);
    }
    final refix = a != null && a['kind'] == 'refix';
    final direct = (job['direct'] as Map?)?.cast<String, dynamic>();
    final items = (job['work_items'] as List).cast<Json>();
    final info = refix ? null : jobProgress(l, job);
    final when = _when(l, job);
    return ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
      if (info != null) ...[JobProgressHeader(info: info), const SizedBox(height: 14)],
      if (job['urgent'] == true && (status == 'open' || status == 'bidding')) ...[
        UrgentCountdown(until: job['urgent_until'] as String?, fee: (job['urgent_fee_inr'] as num?) ?? 49),
        const SizedBox(height: 12),
      ],
      if (job['urgent_lapsed'] == true && !_lapsedDismissed && (status == 'open' || status == 'bidding')) ...[
        UrgentLapsedBanner(fee: (job['urgent_fee_inr'] as num?) ?? 49, onKeepOpen: () => setState(() => _lapsedDismissed = true), onCancel: () => _cancelOpen(job)),
        const SizedBox(height: 12),
      ],
      Wrap(spacing: 8, runSpacing: 8, children: [for (final t in (job['trades'] as List).toSet()) TradeChip(t as String)]),
      const SizedBox(height: 8),
      Row(children: [
        const Icon(Icons.place_outlined, size: 18, color: BC.inkSoft),
        const SizedBox(width: 4),
        Expanded(child: Text('${job['locality'] ?? ''}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: BC.inkSoft, fontWeight: FontWeight.w600, fontSize: 15))),
      ]),
      if (when != null) ...[
        const SizedBox(height: 2),
        Row(children: [
          const Icon(Icons.event_available_rounded, size: 18, color: BC.inkSoft),
          const SizedBox(width: 4),
          Expanded(child: Text(when, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: BC.inkSoft, fontWeight: FontWeight.w600, fontSize: 15))),
        ]),
      ],
      if (job['edited_at'] != null && (status == 'open' || status == 'bidding')) ...[
        const SizedBox(height: 2),
        Row(children: [
          const Icon(Icons.edit_note_rounded, size: 18, color: BC.inkSoft),
          const SizedBox(width: 4),
          Expanded(child: Text(l.imp1EditedAgo(agoText(l, job['edited_at'] as String?) ?? ''), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: BC.inkSoft, fontWeight: FontWeight.w600, fontSize: 14))),
        ]),
      ],
      const SizedBox(height: 14),
      if (refix) ...[
        InfoBanner(icon: Icons.build_circle_rounded, color: BC.info, text: l.refixCustomerSub((a!['worker'] as Json)['name'] as String)),
        const SizedBox(height: 14),
      ],
      if (a != null) ...[
        ValueListenableBuilder<bool>(
          valueListenable: _acting,
          builder: (_, acting, __) => _NextStep(
              state: state, job: job, a: a, busy: _acting, acting: acting,
              onPay: () => _openPayment(job, (a['worker'] as Json)['name'] as String, a['price_inr'] as num, job['fee_inr'] as num? ?? 30,
                  urgentFee: ((a['payment'] as Map?)?['urgent_fee_inr'] as num?) ?? 0,
                  discount: ((a['payment'] as Map?)?['referral_discount_inr'] as num?) ?? 0,
                  payment: (a['payment'] as Map?)?.cast<String, dynamic>()),
              reload: _load),
        ),
      ] else if (status == 'open' || status == 'bidding') ...[
        if (direct != null) ...[
          InfoBanner(
            icon: direct['state'] == 'pending' ? Icons.hourglass_top_rounded : Icons.groups_rounded,
            color: direct['state'] == 'pending' ? BC.info : BC.inkSoft,
            text: switch (direct['state']) {
              'pending' => l.directWaiting(((direct['worker'] as Map)['name'] as String).split(' ').first),
              'declined' => l.directDeclined(((direct['worker'] as Map)['name'] as String).split(' ').first),
              _ => l.directExpired(((direct['worker'] as Map)['name'] as String).split(' ').first),
            },
          ),
          const SizedBox(height: 10),
        ],
        if (job['can_edit'] == true || openBids.length > 1) ...[
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (job['can_edit'] == true)
              SecondaryButton(key: const ValueKey('editJobBtn'), expand: false, compact: true, icon: Icons.edit_outlined, label: l.imp1EditJob, onPressed: () => _edit(job)),
            if (openBids.length > 1)
              SecondaryButton(key: const ValueKey('compareBtn'), expand: false, compact: true, icon: Icons.compare_arrows_rounded, label: l.imp1Compare, onPressed: () => _compare(job, openBids)),
          ]),
          const SizedBox(height: 10),
        ],
        if (bids.length > 1)
          Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            for (final (code, label) in [('best', l.cxBestMatch), ('price', l.sortPrice), ('rating', l.sortRating), ('verified', l.sortVerified)])
              ChoiceChip(label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis), selected: _sort == code, onSelected: (_) => setState(() => _sort = code)),
            InfoTip(title: l.cxBestMatch, text: l.cxBestMatchInfo),
          ]),
        if (bids.isEmpty) _NoQuotes(longWait: job['no_quotes_24h'] == true, onNudge: () => _nudge(job), onShare: () => _share(job)),
        for (final b in bids) ...[
          const SizedBox(height: 10),
          _BidCard(
            bid: b,
            lowest: bids.length > 1 && priceOf(b) == minPrice,
            onAccept: () => _accept(job, b),
            onChat: () => openChat(context, state, jobId: job['id'] as String, withUser: (b['worker'] as Json)['id'] as String, title: (b['worker'] as Json)['name'] as String),
            onProfile: () => Navigator.of(context).push(customerRoute<void>(builder: (_) => WorkerProfileScreen(state: state, workerId: (b['worker'] as Json)['id'] as String))),
          ),
        ],
        const SizedBox(height: 10),
        TextButton.icon(
          onPressed: () => _cancelOpen(job),
          icon: const Icon(Icons.cancel_outlined, color: BC.danger),
          label: Text(l.cancelJob, style: const TextStyle(color: BC.danger)),
        ),
      ] else ...[
        StatusPill(label: l.statusCancelled, color: BC.closed, bg: BC.closedSoft),
        if (status == 'cancelled' && job['kind'] != 'team') ...[
          const SizedBox(height: 12),
          PrimaryButton(key: const ValueKey('postAgainBtn'), icon: Icons.replay_rounded, label: l.imp1PostAgain, onPressed: () => _postAgain(job)),
        ],
      ],
      const SizedBox(height: 20),
      Text(l.workDetails, style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 8),
      JobMap(lat: (job['lat'] as num).toDouble(), lng: (job['lng'] as num).toDouble(), exact: true, height: 130),
      const SizedBox(height: 12),
      for (final it in items) ...[
        if (it['ai'] is Map) ...[
          AiSummaryCard(
            ai: (it['ai'] as Map).cast<String, dynamic>(),
            uiLang: state.language ?? 'hi',
            customerView: true,
            index: items.length > 1 ? it['index'] as int : null,
            onEdit: job['can_edit'] == true ? () => _editSummary(job, it) : null,
            onReset: job['can_edit'] == true ? () => _saveSummary(job, it, '') : null,
          ),
          const SizedBox(height: 12),
        ],
        WorkItemView(item: it, lang: state.language ?? 'hi'),
        const SizedBox(height: 12),
      ],
    ]);
  }
}

/// No quotes yet: what is happening + three things the customer can do right now (never a dead end).
class _NoQuotes extends StatelessWidget {
  const _NoQuotes({required this.longWait, required this.onNudge, required this.onShare});
  final bool longWait;
  final VoidCallback onNudge, onShare;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return AppCard(
      color: longWait ? BC.pendingSoft : BC.card,
      borderColor: longWait ? BC.pending.withValues(alpha: 0.5) : BC.line,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(longWait ? Icons.lightbulb_rounded : Icons.hourglass_top_rounded, color: BC.pendingInk),
          const SizedBox(width: 8),
          Expanded(child: Text(longWait ? l.noQuotesTitle : l.cxNoQuotesYet, style: context.tt.titleLarge!.copyWith(color: BC.pendingInk))),
          InfoTip(title: l.cxQuoteTipsTitle, text: l.cxQuoteTips),
        ]),
        const SizedBox(height: 12),
        PrimaryButton(icon: Icons.notifications_active_rounded, label: l.remindWorkers, onPressed: onNudge),
        const SizedBox(height: 10),
        SecondaryButton(icon: Icons.share_rounded, label: l.cxShareJob, onPressed: onShare),
      ]),
    );
  }
}

/// Yes/No dialog, ONLY for things that cannot be undone (cancel, send back, report). Everything else just happens.
Future<bool> askConfirm(BuildContext context, String title, String body, String yes, {bool danger = false}) async {
  final l = L.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: Text(l.cancel)),
        FilledButton(onPressed: () => Navigator.pop(c, true), style: danger ? FilledButton.styleFrom(backgroundColor: BC.danger) : null, child: Text(yes)),
      ],
    ),
  );
  return ok == true;
}

/// ONE card that always says what happens next and offers the one action that matters.
class _NextStep extends StatelessWidget {
  const _NextStep({required this.state, required this.job, required this.a, required this.onPay, required this.reload, required this.busy, required this.acting});
  final AppState state;
  final Json job, a;
  final VoidCallback onPay;
  final Future<void> Function({bool silent}) reload;
  final ValueNotifier<bool> busy; // shared "an action is running" flag (also pauses polling)
  final bool acting;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final w = a['worker'] as Json;
    final name = w['name'] as String;
    final pay = a['payment'] as Json?;
    final refix = a['kind'] == 'refix'; // free warranty visit: nothing to pay, nothing to rate
    final escrow = pay?['escrow_state'] as String? ?? (refix ? 'free' : 'created');
    final status = job['status'] as String;
    final rated = (a['ratings'] as Map)['customer_to_worker'] != null;
    final tr = a['tracking'] as Json?;
    final warranty = (a['warranty'] as Map?)?.cast<String, dynamic>();
    final codeView = (a['start_code'] as Map?)?.cast<String, dynamic>();
    final att = (a['attendance'] as List).cast<Json>();

    // The progress header above already says WHAT is happening (title + what comes next); this card holds the
    // worker, the facts and the one action. Re-fix visits have no header, so they keep their own title.
    Widget hero({required IconData icon, required Color color, required String title, String? sub, Widget? child, Widget? action}) => Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(color: BC.card, borderRadius: BorderRadius.circular(BC.rLg), border: Border.all(color: color.withValues(alpha: 0.35))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (refix)
              Row(children: [
                CircleAvatar(radius: 24, backgroundColor: color, child: Icon(icon, color: Colors.white)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                    if (sub != null) Text(sub, style: const TextStyle(color: BC.inkSoft, fontSize: 15)),
                  ]),
                ),
              ])
            else if (sub != null)
              Text(sub, style: const TextStyle(color: BC.inkSoft, fontSize: 15, height: 1.4)),
            if (child != null) ...[if (refix || sub != null) const SizedBox(height: 14), child],
            if (action != null) ...[const SizedBox(height: 14), action],
          ]),
        );

    final workerHead = Row(children: [
      CircleAvatar(radius: 22, backgroundColor: BC.brand, child: Text(initials(name), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700))),
      const SizedBox(width: 10),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          StarBadge(w['rating'] as num, count: w['rating_count'] as int),
        ]),
      ),
      MoneyText(a['price_inr'] as num, size: MoneySize.l),
    ]);
    // accepted quote: the price can't be changed at the site (trust label, same text on the worker side)
    final workerRow = refix
        ? workerHead
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [workerHead, const SizedBox(height: 8), const PriceLockedLine()]);

    late final Widget main;
    if (status == 'disputed') {
      main = hero(icon: Icons.gavel_rounded, color: BC.danger, title: l.statusDisputed, child: workerRow);
    } else if (escrow == 'created') {
      main = hero(
        icon: Icons.account_balance_wallet_rounded,
        color: BC.brand,
        title: l.payToConfirm(name),
        child: workerRow,
        action: FilledButton.icon(onPressed: onPay, style: FilledButton.styleFrom(backgroundColor: BC.money), icon: const Icon(Icons.lock_rounded), label: BtnLabel(l.payNow)),
      );
    } else if (status == 'assigned' && tr == null) {
      main = hero(icon: Icons.schedule_rounded, color: BC.info, title: l.workerWillStart(name), child: workerRow);
    } else if (status == 'assigned' && tr != null && tr['arrived'] != true) {
      main = hero(
        icon: Icons.two_wheeler_rounded,
        color: BC.info,
        title: l.workerOnTheWay(name),
        sub: l.distanceEta((tr['distance_km'] as num).toStringAsFixed(1), (tr['eta_min'] as num).toInt()),
        action: SecondaryButton(icon: Icons.share_rounded, label: l.shareTrip, onPressed: () => showShareTripSheet(context, state.api, job['id'] as String)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TrackingMap(
            houseLat: (job['lat'] as num).toDouble(),
            houseLng: (job['lng'] as num).toDouble(),
            workerLat: (tr['worker_lat'] as num?)?.toDouble(),
            workerLng: (tr['worker_lng'] as num?)?.toDouble(),
            route: tr['route'] as List?,
          ),
          const SizedBox(height: 10),
          workerRow,
        ]),
      );
    } else if (status == 'assigned' || status == 'in_progress') {
      final done = a['worker_done_at'] != null;
      if (a['rework_open'] == true) {
        final round = (a['rework_count'] as num?)?.toInt() ?? 1;
        main = hero(
          icon: Icons.replay_rounded,
          color: BC.pendingInk,
          title: l.reworkWaiting(name),
          sub: l.reworkWaitingSub(round, round + ((a['rework_left'] as num?)?.toInt() ?? 0)),
          child: workerRow,
        );
      } else if (done) {
        final hours = hoursUntil(a['auto_confirm_at'] as String?);
        final note = (a['worker_done_note'] as String?) ?? '';
        main = hero(
          icon: Icons.task_alt_rounded,
          color: BC.money,
          title: l.workerSaysDone(name),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            workerRow,
            const SizedBox(height: 12),
            Text(l.compareTitle, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            const SizedBox(height: 8),
            BeforeAfter(
              before: ((a['before_photos'] as List?) ?? const []).cast<String>(),
              after: ((a['proof_photos'] as List?) ?? const []).cast<String>(),
            ),
            if (note.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text('${l.workerNoteLabel}: $note', maxLines: 5, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, height: 1.4)),
            ],
            if (hours != null) ...[
              const SizedBox(height: 12),
              InfoBanner(icon: Icons.timer_rounded, color: BC.pendingInk, text: l.doneBannerCountdown(hours)),
            ],
          ]),
          action: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            PrimaryButton(color: BC.money, icon: Icons.task_alt_rounded, label: l.yesWorkDone, busy: acting, onPressed: () => _confirmDone(context, ask: false)),
            const SizedBox(height: 10),
            SecondaryButton(icon: Icons.replay_rounded, label: l.notDoneSendBack, onPressed: acting ? null : () => _sendBack(context, name)),
          ]),
        );
      } else {
        main = hero(
          icon: Icons.construction_rounded,
          color: BC.info,
          title: l.workerAtSite(name),
          sub: att.isNotEmpty ? l.attendanceDays(att.length) : null,
          child: workerRow,
          action: FilledButton.icon(
            onPressed: acting ? null : () => _confirmDone(context),
            style: FilledButton.styleFrom(backgroundColor: BC.money),
            icon: const Icon(Icons.task_alt_rounded),
            label: BtnLabel(l.workIsDone),
          ),
        );
      }
    } else if (status == 'completed' && !rated && escrow == 'held') {
      main = hero(
        icon: Icons.star_rounded,
        color: BC.brand,
        title: l.rateToRelease,
        sub: l.ratingRequiredExplain(inr(pay?['worker_payout_inr'] as num?)),
        child: workerRow,
        action: FilledButton.icon(onPressed: () => _rate(context), icon: const Icon(Icons.star_rounded), label: BtnLabel(l.rateNow)),
      );
    } else if (refix) {
      main = hero(icon: Icons.verified_rounded, color: BC.money, title: l.refixDoneTitle, sub: l.refixDoneSub, child: workerRow);
    } else {
      main = hero(
        icon: Icons.verified_rounded,
        color: BC.money,
        title: l.allDone,
        sub: pay == null ? null : l.escrowReleased(inr(pay['worker_payout_inr'] as num)),
        child: a['auto_confirmed'] == true && escrow == 'released'
            ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [workerRow, const SizedBox(height: 10), InfoBanner(icon: Icons.timer_rounded, color: BC.money, text: l.autoReleasedCustomer)])
            : workerRow,
        action: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // The end of a job is never a dead end: hire the same worker again, or go back to Home.
          PrimaryButton(icon: Icons.replay_circle_filled_rounded, label: l.hireAgain, onPressed: () => _hireAgain(context)),
          if (pay != null) ...[
            const SizedBox(height: 10),
            SecondaryButton(icon: Icons.receipt_long_rounded, label: l.viewReceipt, onPressed: () => _openReceipt(context, pay, name, warranty)),
          ],
        ]),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      main,
      // The 4-digit start code: shown big after paying, until the worker has typed it.
      if (codeView != null && codeView['needed'] == true && status != 'disputed') ...[
        const SizedBox(height: 12),
        StartCodeCard(view: codeView, workerName: name),
      ],
      if (warranty != null && ((warranty['days'] as num?) ?? 0) > 0 && (escrow == 'released' || escrow == 'split')) ...[
        const SizedBox(height: 12),
        _WarrantyCard(state: state, job: job, a: a, warranty: warranty, workerName: name, reload: reload),
      ],
      if (pay != null && escrow != 'created') ...[
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(BC.rMd), border: Border.all(color: BC.line)),
          child: Row(children: [
            Expanded(child: EscrowLine(state: escrow, amount: escrow == 'held' ? pay['amount_inr'] as num : pay['worker_payout_inr'] as num)),
            TextButton(onPressed: () => _openReceipt(context, pay, name, warranty), child: Text(l.receipt)),
          ]),
        ),
      ],
      const SizedBox(height: 10),
      OutlinedButton.icon(
        onPressed: () => openChat(context, state, jobId: job['id'] as String, withUser: w['id'] as String, title: name),
        icon: const Icon(Icons.chat_bubble_outline_rounded),
        label: BtnLabel(l.chatWithWorker),
      ),
      if (status != 'disputed' && escrow == 'held') ...[
        const SizedBox(height: 4),
        TextButton.icon(
          onPressed: acting ? null : () => _dispute(context),
          icon: const Icon(Icons.report_gmailerrorred_rounded, color: BC.danger),
          label: Text(l.reportProblem, style: const TextStyle(color: BC.danger)),
        ),
      ],
      // ---- before work starts: the customer can always walk away (money back in full) or pick someone else
      if (status == 'assigned' && a['started_at'] == null) ...[
        if (a['can_report_no_show'] == true) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: BC.danger.withValues(alpha: 0.07), borderRadius: BorderRadius.circular(BC.r), border: Border.all(color: BC.danger.withValues(alpha: 0.4))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(l.noShowTitle, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: BC.danger)),
              Text(l.noShowSub, style: BC.subtle),
              const SizedBox(height: 10),
              PrimaryButton(color: BC.danger, icon: Icons.person_off_rounded, label: l.noShowBtn, busy: acting, onPressed: () => _noShow(context)),
            ]),
          ),
        ],
        if (a['worker_suspended'] == true) ...[
          const SizedBox(height: 10),
          InfoBanner(icon: Icons.block_rounded, color: BC.danger, text: l.workerSuspendedBanner),
        ],
        const SizedBox(height: 6),
        Row(children: [
          Expanded(
            child: TextButton.icon(
              onPressed: acting ? null : () => _changeWorker(context),
              icon: const Icon(Icons.swap_horiz_rounded),
              label: Text(l.changeWorker, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
          Expanded(
            child: TextButton.icon(
              onPressed: acting ? null : () => _cancelHire(context),
              icon: const Icon(Icons.cancel_outlined, color: BC.danger),
              label: Text(l.cancelJob, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: BC.danger)),
            ),
          ),
        ]),
      ],
      if (((a['timeline'] as List?) ?? const []).isNotEmpty) ...[
        const SizedBox(height: 10),
        CompletionTimeline(events: (a['timeline'] as List).cast<Json>()),
      ],
      // ---- demo only: pretend time passes (48 h auto-confirm, arrival time, support's decision)
      if (status == 'disputed') DemoTimeSkip(state: state, jobId: job['id'] as String, label: l.demoSkipSupport, by: const Duration(hours: 24), onDone: () => reload()),
      if (status == 'in_progress' && a['auto_confirm_at'] != null)
        DemoTimeSkip(state: state, jobId: job['id'] as String, label: l.demoSkip48, by: const Duration(hours: 48), onDone: () => reload()),
      if (status == 'assigned' && a['started_at'] == null && a['can_report_no_show'] != true && a['no_show_after'] != null)
        DemoTimeSkip(state: state, jobId: job['id'] as String, label: l.demoSkipEta, by: const Duration(hours: 2), onDone: () => reload()),
    ]);
  }

  /// Receipt with a way forward (the receipt screen itself belongs to payments): hire again, or back to Home.
  void _openReceipt(BuildContext context, Json pay, String name, Map<String, dynamic>? warranty) {
    Navigator.of(context).push(customerRoute<void>(
        builder: (_) => _ReceiptWithNext(
              state: state,
              jobId: job['id'] as String,
              child: ReceiptScreen(payment: pay, workerName: name, trades: (job['trades'] as List).cast<String>(), warrantyDays: (warranty?['days'] as num?)?.toInt() ?? 0, state: state, jobId: job['id'] as String),
            )));
  }

  Future<void> _hireAgain(BuildContext context) async {
    final posted = await hireAgain(context, state, jobId: job['id'] as String);
    if (posted == true && context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
  }

  /// One action at a time; polling pauses meanwhile; errors become friendly snackbars.
  Future<void> _guard(BuildContext context, Future<void> Function() fn) async {
    if (busy.value) return;
    busy.value = true;
    try {
      await fn();
    } catch (e) {
      if (context.mounted) showError(context, e);
    } finally {
      busy.value = false;
    }
  }

  void _snack(BuildContext context, String text, {Color color = BC.ink}) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(backgroundColor: color, content: Text(text, style: const TextStyle(fontSize: 15, height: 1.4, color: Colors.white))));
  }

  Future<bool> _ask(BuildContext context, String title, String body, String yes, {bool danger = false}) =>
      askConfirm(context, title, body, yes, danger: danger);

  Future<void> _sendBack(BuildContext context, String name) async {
    final l = L.of(context);
    final r = await showSendBackSheet(context, left: (a['rework_left'] as num?)?.toInt() ?? 0);
    if (r == null || !context.mounted) return;
    await _guard(context, () async {
      final keys = await uploadPhotos(state.api, r.photos);
      final out = await state.api.sendBack(job['id'] as String, reasons: r.reasons, note: r.note, photos: keys);
      await reload();
      _snack(context, out['outcome'] == 'disputed' ? l.sentBackDisputed : l.sentBackDone(name), color: out['outcome'] == 'disputed' ? BC.danger : BC.money);
    });
  }

  Future<void> _noShow(BuildContext context) async {
    final l = L.of(context);
    if (!await _ask(context, l.noShowBtn, l.noShowConfirmBody, l.noShowBtn, danger: true) || !context.mounted) return;
    await _guard(context, () async {
      final out = await state.api.reportNoShow(job['id'] as String);
      await reload();
      final refunded = (out['refunded_inr'] as num?) ?? 0;
      _snack(context, refunded > 0 ? l.noShowDone(inr(refunded)) : l.noShowDoneFree, color: BC.money);
    });
  }

  Future<void> _changeWorker(BuildContext context) async {
    final l = L.of(context);
    if (!await _ask(context, l.changeWorker, l.changeWorkerBody, l.changeWorker) || !context.mounted) return;
    await _guard(context, () async {
      await state.api.reopenJob(job['id'] as String);
      await reload();
      _snack(context, l.changeWorkerDone, color: BC.money);
    });
  }

  Future<void> _cancelHire(BuildContext context) async {
    final l = L.of(context);
    if (!await _ask(context, l.cancelJob, l.cancelHireBody, l.cancelJob, danger: true) || !context.mounted) return;
    await _guard(context, () async {
      final out = await state.api.cancelJob(job['id'] as String);
      await reload();
      final refunded = (out['refunded_inr'] as num?) ?? 0;
      _snack(context, refunded > 0 ? l.cancelledRefund(inr(refunded)) : l.cancelledFree);
    });
  }

  /// [ask]: a confirmation question only when the worker has NOT said "finished" yet (the customer might have
  /// tapped by mistake). When the worker finished, "Yes, work is done" is already the explicit answer.
  Future<void> _confirmDone(BuildContext context, {bool ask = true}) async {
    final l = L.of(context);
    if (ask && (!await _ask(context, l.workDoneQ, l.workDoneSub, l.yesDone) || !context.mounted)) return;
    await _guard(context, () async {
      await state.api.completeJob(job['id'] as String);
      await reload();
      if (context.mounted && a['kind'] != 'refix') await _rate(context); // a free re-fix has nothing to rate
    });
  }

  Future<void> _rate(BuildContext context) async {
    final done = await Navigator.of(context).push<bool>(customerRoute(builder: (_) => RateWorkerScreen(state: state, job: job, a: a)));
    if (done == true) await reload();
  }

  Future<void> _dispute(BuildContext context) async {
    final l = L.of(context);
    final c = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(l.reportProblem),
        content: TextField(controller: c, maxLines: 4, maxLength: 1000, decoration: InputDecoration(hintText: l.disputeHint)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: Text(l.cancel)),
          FilledButton(onPressed: () => Navigator.pop(d, true), child: Text(l.submit)),
        ],
      ),
    );
    final text = c.text.trim();
    if (ok != true || text.length < 5 || !context.mounted) return;
    await _guard(context, () async {
      await state.api.dispute(job['id'] as String, text);
      await reload();
      _snack(context, l.reportedSnack);
    });
  }
}

/// "Fair price · 4.8★ · 1.2 km · Police verified" from the server's `match_reasons`.
String matchWhy(L l, Json bid) {
  final out = <String>[];
  for (final r in ((bid['match_reasons'] as List?) ?? const []).cast<Map>()) {
    final v = r['value'];
    switch (r['code']) {
      case 'fair':
        out.add(l.cxFairPrice);
      case 'rating':
        out.add('${(v as num).toStringAsFixed(1)}★');
      case 'distance':
        out.add(l.cxKmAway((v as num).toStringAsFixed(1)));
      case 'police':
        out.add(l.policeVerified);
      case 'level':
        out.add(levelLabel(l, v as String?));
      case 'jobs':
        out.add(l.jobsDone((v as num).toInt()));
      case 'fast':
        out.add(l.cxRepliesFast);
    }
  }
  return out.join(' · ');
}

class _BidCard extends StatelessWidget {
  const _BidCard({required this.bid, required this.lowest, required this.onAccept, required this.onChat, required this.onProfile});
  final Json bid;
  final bool lowest;
  final VoidCallback onAccept, onChat, onProfile;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final w = bid['worker'] as Json;
    final badges = (w['badges'] as List).cast<String>();
    final best = bid['best_match'] == true;
    final today = bid['can_come_today'] == true;
    final km = (bid['distance_km'] as num?)?.toDouble();
    final why = best ? matchWhy(l, bid) : '';
    return AppCard(
      padding: EdgeInsets.zero,
      borderColor: best ? BC.money : BC.line,
      shadow: best,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (best)
          Container(
            key: const ValueKey('bestMatch'),
            color: BC.moneySoft,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.workspace_premium_rounded, color: BC.money, size: 22),
                const SizedBox(width: 6),
                Expanded(child: Text(l.cxBestMatch, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.titleMedium!.copyWith(color: BC.money, fontWeight: FontWeight.w800))),
              ]),
              if (why.isNotEmpty) Text(why, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.tt.bodyMedium!.copyWith(color: BC.inkSoft)),
            ]),
          ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            InkWell(
              onTap: onProfile,
              child: Row(children: [
                CircleAvatar(radius: 26, backgroundColor: BC.brand, child: Text(initials(w['name'] as String), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700))),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Flexible(child: Text(w['name'] as String, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
                      WorkerMarks(w),
                    ]),
                    Row(children: [
                      StarBadge(w['rating'] as num),
                      Flexible(child: Text('  ·  ${l.jobsDone((w['completed_jobs'] as num).toInt())}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: BC.inkSoft, fontWeight: FontWeight.w600))),
                    ]),
                  ]),
                ),
                const SizedBox(width: 8),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  MoneyText(bid['price_inr'] as num, size: MoneySize.l, alignment: AlignmentDirectional.centerEnd),
                  if (lowest) StatusPill(label: l.lowest, color: BC.money, bg: BC.moneySoft),
                ]),
              ]),
            ),
            if (bid['fair'] is Map) ...[
              const SizedBox(height: 10),
              FairBidBadge(fair: (bid['fair'] as Map).cast<String, dynamic>()),
            ],
            if (bid['expires_at'] != null && bid['status'] == 'pending') ...[
              const SizedBox(height: 8),
              QuoteExpiry(expiresAt: bid['expires_at'] as String?),
            ],
            if (today || km != null || bid['schedule_flag'] != null || AvailabilityChip.has(w['availability']) || (w['level'] != null && w['level'] != 'helper') || ((bid['warranty_days'] as num?) ?? 0) > 0) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 6, runSpacing: 6, children: [
                if (today) StatusPill(key: const ValueKey('canComeToday'), label: l.cxCanComeToday, color: BC.info, bg: BC.infoSoft, icon: Icons.bolt_rounded),
                if (km != null) StatusPill(label: l.cxKmAway(km.toStringAsFixed(1)), color: BC.inkSoft, bg: BC.closedSoft, icon: Icons.near_me_rounded),
                if (bid['schedule_flag'] != null)
                  StatusPill(
                      key: const ValueKey('scheduleFlag'),
                      label: bid['schedule_flag'] == 'busy_on_day' ? l.f2BusyOnDay : l.f2HalfOnDay,
                      color: BC.pendingInk,
                      bg: BC.pendingSoft,
                      icon: Icons.event_busy_rounded)
                else
                  AvailabilityChip(availability: w['availability']),
                LevelChip(w['level'] as String?),
                WarrantyChip(((bid['warranty_days'] as num?) ?? 0).toInt()),
              ]),
            ],
            if (badges.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final b in badges)
                  StatusPill(label: '🏅 ${badgeLabel(l, b, w['rating'] as num, w['rating_count'] as int)}', color: const Color(0xFFB45309), bg: BC.pendingSoft),
              ]),
            ],
            const SizedBox(height: 12),
            Row(children: [
              SizedBox(
                width: 52,
                height: 52,
                child: IconButton.outlined(
                  onPressed: onChat,
                  tooltip: l.chat,
                  style: IconButton.styleFrom(side: const BorderSide(color: BC.line), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(BC.r))),
                  icon: const Icon(Icons.chat_bubble_outline_rounded),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton.icon(
                  onPressed: bid['status'] == 'pending' && bid['expired'] != true ? onAccept : null,
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52), backgroundColor: best ? BC.money : null),
                  icon: const Icon(Icons.handshake_rounded),
                  label: Text(l.accept, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ]),
          ]),
        ),
      ]),
    );
  }
}

/// The receipt (owned by the payments screen) with a way forward under it: back to Home, or hire the same worker again.
class _ReceiptWithNext extends StatelessWidget {
  const _ReceiptWithNext({required this.state, required this.jobId, required this.child});
  final AppState state;
  final String jobId;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Column(children: [
      Expanded(child: child),
      Material(
        color: Colors.white,
        elevation: 6,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: Row(children: [
              Expanded(child: SecondaryButton(icon: Icons.home_rounded, label: l.cxBackHome, onPressed: () => Navigator.of(context).popUntil((r) => r.isFirst))),
              const SizedBox(width: 10),
              Expanded(
                child: PrimaryButton(
                  icon: Icons.replay_circle_filled_rounded,
                  label: l.hireAgain,
                  onPressed: () async {
                    final posted = await hireAgain(context, state, jobId: jobId);
                    if (posted == true && context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
                  },
                ),
              ),
            ]),
          ),
        ),
      ),
    ]);
  }
}

/// C5 — five parameters; Overall = average of the four operational ones (computed, not asked).
class RateWorkerScreen extends StatefulWidget {
  const RateWorkerScreen({super.key, required this.state, required this.job, required this.a});
  final AppState state;
  final Json job, a;
  @override
  State<RateWorkerScreen> createState() => _RateWorkerScreenState();
}

class _RateWorkerScreenState extends State<RateWorkerScreen> {
  final _v = {'quality': 0, 'timeliness': 0, 'behaviour': 0, 'value_for_money': 0};
  final _comment = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  double get _overall => _v.values.every((x) => x > 0) ? _v.values.reduce((a, b) => a + b) / 4 : 0;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final w = widget.a['worker'] as Json;
    final pay = widget.a['payment'] as Json?;
    final labels = {
      'quality': (l.rateQuality, Icons.construction_rounded),
      'timeliness': (l.rateTimeliness, Icons.schedule_rounded),
      'behaviour': (l.rateBehaviour, Icons.sentiment_satisfied_rounded),
      'value_for_money': (l.rateValue, Icons.currency_rupee_rounded),
    };
    return Scaffold(
      appBar: AppBar(title: Text(l.rateName(w['name'] as String))),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        InfoBanner(icon: Icons.lock_clock_rounded, color: const Color(0xFF92400E), text: l.ratingRequiredExplain(inr(pay?['worker_payout_inr'] as num?))),
        const SizedBox(height: 16),
        for (final e in labels.entries)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Icon(e.value.$2, color: BC.inkSoft),
                    const SizedBox(width: 8),
                    Text(e.value.$1, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                  ]),
                  const SizedBox(height: 6),
                  StarInput(value: _v[e.key]!, onChanged: (x) => setState(() => _v[e.key] = x), size: 44),
                ]),
              ),
            ),
          ),
        Card(
          color: BC.ink,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(children: [
              Text(l.overallExperience, style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w700)),
              const Spacer(),
              const Icon(Icons.star_rounded, color: BC.pending, size: 30),
              Text(_overall == 0 ? '—' : _overall.toStringAsFixed(2),
                  style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w700, fontFeatures: BC.tabular)),
            ]),
          ),
        ),
        const SizedBox(height: 14),
        TextField(controller: _comment, maxLines: 3, maxLength: 500, decoration: InputDecoration(hintText: l.commentOptional)),
        const SizedBox(height: 10),
        FilledButton.icon(
          onPressed: _overall == 0 || _busy
              ? null
              : () async {
                  setState(() => _busy = true);
                  try {
                    final r = await widget.state.api.rateWorker(widget.job['id'] as String, {..._v, 'comment': _comment.text.trim().isEmpty ? null : _comment.text.trim()});
                    if (!context.mounted) return;
                    HapticFeedback.heavyImpact();
                    await showDialog<void>(
                      context: context,
                      builder: (c) => AlertDialog(
                        icon: const Icon(Icons.payments_rounded, color: BC.money, size: 64),
                        title: Text(l.paymentReleased, textAlign: TextAlign.center),
                        content: Text(l.paymentReleasedSub(inr(((r['payment'] as Map?)?['worker_payout_inr'] as num?) ?? 0), w['name'] as String),
                            textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
                        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: Text(l.ok))],
                      ),
                    );
                    if (context.mounted) Navigator.pop(context, true);
                  } catch (e) {
                    if (context.mounted) {
                      showError(context, e);
                      // rated twice / released automatically while this screen was open: nothing left to do here
                      if (e is ApiException && e.code == 'err.already_rated') Navigator.pop(context, true);
                    }
                  } finally {
                    if (mounted) setState(() => _busy = false);
                  }
                },
          icon: const Icon(Icons.lock_open_rounded),
          label: BtnLabel(l.submitAndRelease),
        ),
      ]),
    );
  }
}


/// After release: "Guaranteed until ..." with "Problem came back" (free re-fix by the same worker), or why it is not possible.
class _WarrantyCard extends StatefulWidget {
  const _WarrantyCard({required this.state, required this.job, required this.a, required this.warranty, required this.workerName, required this.reload});
  final AppState state;
  final Json job, a, warranty;
  final String workerName;
  final Future<void> Function({bool silent}) reload;
  @override
  State<_WarrantyCard> createState() => _WarrantyCardState();
}

class _WarrantyCardState extends State<_WarrantyCard> {
  bool _busy = false;

  String _date(String iso) => humanDate(L.of(context), iso) ?? '';

  Future<void> _report() async {
    final l = L.of(context);
    final r = await showModalBottomSheet<(String, List<String>)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _WarrantySheet(workerName: widget.workerName),
    );
    if (r == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final keys = await uploadPhotos(widget.state.api, r.$2);
      final out = await widget.state.api.requestRefix(widget.job['id'] as String, reason: r.$1, photos: keys);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          backgroundColor: BC.money, content: Text(l.warrantyRequested(widget.workerName), style: const TextStyle(fontSize: 15, height: 1.4, color: Colors.white))));
      await widget.reload();
      if (mounted) {
        await Navigator.of(context).push(customerRoute<void>(builder: (_) => CustomerJobScreen(state: widget.state, jobId: out['job_id'] as String)));
        await widget.reload();
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final w = widget.warranty;
    final until = w['until'] as String?;
    final reason = w['reason'] as String?;
    final Widget body;
    if (w['can_request'] == true && until != null) {
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(l.warrantyUntil(_date(until)), style: BC.subtle),
        const SizedBox(height: 12),
        PrimaryButton(icon: Icons.build_circle_rounded, label: l.warrantyProblem, busy: _busy, color: BC.info, onPressed: _report),
      ]);
    } else if (reason == 'open') {
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(l.warrantyOpen, style: BC.subtle),
        if (w['open_job_id'] != null) ...[
          const SizedBox(height: 10),
          SecondaryButton(
            icon: Icons.visibility_rounded,
            label: l.warrantyOpenView,
            onPressed: () => Navigator.of(context).push(customerRoute<void>(builder: (_) => CustomerJobScreen(state: widget.state, jobId: w['open_job_id'] as String))),
          ),
        ],
      ]);
    } else if (reason == 'limit') {
      body = Text(l.warrantyLimit((w['refixes_used'] as num).toInt(), (w['refixes_max'] as num).toInt()), style: BC.subtle);
    } else {
      body = Text(until == null ? l.warrantyChip((w['days'] as num).toInt()) : l.warrantyExpired(_date(until)), style: BC.subtle);
    }
    return AppCard(
      color: BC.infoSoft,
      borderColor: BC.info.withValues(alpha: 0.35),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const IconBadge(Icons.build_circle_rounded, color: BC.info, size: 40, solid: true),
          const SizedBox(width: 12),
          Expanded(child: Text(l.warrantyTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.titleLarge)),
          WarrantyChip((w['days'] as num).toInt()),
        ]),
        const SizedBox(height: 10),
        body,
      ]),
    );
  }
}

/// "Problem came back": what happened + at least one photo.
class _WarrantySheet extends StatefulWidget {
  const _WarrantySheet({required this.workerName});
  final String workerName;
  @override
  State<_WarrantySheet> createState() => _WarrantySheetState();
}

class _WarrantySheetState extends State<_WarrantySheet> {
  final _reason = TextEditingController();
  List<String> _photos = [];

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ok = _reason.text.trim().length >= 5 && _photos.isNotEmpty;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(l.warrantySheetTitle, style: context.tt.titleLarge),
            const SizedBox(height: 6),
            Text(l.warrantySheetSub(widget.workerName), style: BC.subtle),
            const SizedBox(height: 14),
            TextField(controller: _reason, maxLines: 3, maxLength: 500, decoration: InputDecoration(hintText: l.warrantyReasonHint), onChanged: (_) => setState(() {})),
            const SizedBox(height: 4),
            Text(l.warrantyPhotosHint, style: BC.caption),
            const SizedBox(height: 8),
            PhotoPickerRow(photos: _photos, onChanged: (p) => setState(() => _photos = p)),
            const SizedBox(height: 16),
            PrimaryButton(
              icon: Icons.build_circle_rounded,
              color: BC.info,
              label: l.warrantySend,
              onPressed: ok ? () => Navigator.pop(context, (_reason.text.trim(), _photos)) : null,
            ),
          ]),
        ),
      ),
    );
  }
}
