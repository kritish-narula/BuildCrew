import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/speech.dart';
import '../../core/api.dart';
import '../../core/location.dart';
import '../../core/app_state.dart';
import '../../core/feed_logic.dart';
import '../../core/imp2_logic.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/ai_widgets.dart';
import '../../widgets/common.dart';
import '../../widgets/imp1_widgets.dart' show JobChangedNote;
import '../../widgets/imp2_widgets.dart';
import '../../widgets/feat1_widgets.dart';
import '../../widgets/maps.dart';
import '../../widgets/media.dart';
import '../../widgets/money_widgets.dart';
import '../../widgets/pay3_widgets.dart';
import '../../widgets/wk5_widgets.dart';
import '../../widgets/schedule.dart';
import '../../widgets/team_widgets.dart';
import '../../widgets/travel.dart';
import '../common/chat.dart';
import '../onboarding/onboarding.dart' show nativeName;
import 'quote_submit.dart';

/// S5 — Work 1, Work 2… each with photos, translated text, a big audio player and a
/// "Show text" toggle. Below: price with huge numerals + voice input. One action: send price.
class JobDetailScreen extends StatefulWidget {
  const JobDetailScreen({super.key, required this.state, required this.jobId});
  final AppState state;
  final String jobId;
  @override
  State<JobDetailScreen> createState() => _JobDetailScreenState();
}

class _JobDetailScreenState extends State<JobDetailScreen> {
  final _price = TextEditingController();
  Json? _job;
  bool _failed = false;
  bool _sending = false;
  bool _prefilled = false; // pre-fill once (his own earlier quote only), never again (or the field can't be cleared)
  bool _spoken = false; // auto-read the job summary once per open
  TravelEstimate? _travel; // fx7: "6.2 km · about 18 min by bike" before he is hired
  bool _routeAsked = false;

  static const _step = quoteStep;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _auto?.stop();
    AudioFocus.instance.release(this);
    AudioHub.instance.stopAll();
    _price.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final j = await widget.state.api.workerJob(widget.jobId);
      if (!mounted) return;
      unawaited(SeenJobs.mark(widget.jobId)); // opened: the feed's "NEW" badge goes (after its first 3 minutes)
      if (!_prefilled && _price.text.isEmpty) {
        _prefilled = true;
        // fx7: only his own earlier quote; otherwise the field starts empty ("Type your price"), no estimate.
        final start = suggestedQuote(j);
        if (start != null) _price.text = '$start';
      }
      setState(() {
        _job = j;
        _failed = false;
        _travel = _travel?.route != null ? _travel : quickTravel(j);
      });
      _autoRead(j);
      if (!_routeAsked) {
        _routeAsked = true;
        fetchTravel(j).then((t) {
          if (mounted && t != null) setState(() => _travel = t);
        });
      }
    } catch (_) {
      if (mounted && _job == null) setState(() => _failed = true);
    }
  }

  String _speech(L l, Json job) {
    final items = (job['work_items'] as List).cast<Json>();
    final where = '${job['address']}${job['distance_km'] != null ? ' · ${l.kmAway((job['distance_km'] as num).toStringAsFixed(1))}' : ''}';
    return [
      where,
      for (final it in items) '${l.workN(it['index'] as int)}. ${tradeLabel(l, it['trade'] as String)}. ${it['text'] ?? ''}',
    ].join('. ');
  }

  AutoRead? _auto;

  void _autoRead(Json job) {
    if (_spoken || !mounted) return;
    _spoken = true;
    _auto = ReadAloud.auto(_speech(L.of(context), job), widget.state.language ?? 'hi', owner: this);
  }

  Future<void> _toggleSave() async {
    final j = _job;
    if (j == null) return;
    final now = await toggleSaveJob(context, widget.state, widget.jobId, saved: j['saved'] == true);
    if (mounted) setState(() => _job = {...j, 'saved': now, if (now) 'hidden': false});
  }

  Future<void> _hide() async {
    final nav = Navigator.of(context);
    if (await hideJobWithUndo(context, widget.state, widget.jobId) && mounted) nav.pop(); // the Undo snackbar stays on the feed screen
  }

  int? get _amount => int.tryParse(_price.text.replaceAll(RegExp(r'[^0-9]'), ''));

  void _nudge(int delta) {
    tapFeedback();
    final job = _job;
    setState(() => _price.text = '${nudgePrice(_amount, delta, job == null ? minQuoteInr : lowestQuote(job))}');
  }

  /// fx7: the same rule as the quick sheet - nothing typed / under ₹100 / under the minimum wage = Send stays off.
  bool _canSend(Json? job) => job != null && quoteBlock(job, _amount) == null;

  Future<void> _send() async {
    final amt = _amount;
    if (_sending || !_canSend(_job)) return;
    setState(() => _sending = true);
    try {
      // the same path as the feed's quick "Send price" sheet (validation, offline queue, confirmation, errors)
      final ok = await submitQuote(context, widget.jobId, amt);
      if (ok && mounted) Navigator.of(context).pop();
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final lang = widget.state.language ?? 'hi';
    final job = _job;
    final canQuote = job != null && _canQuote(job);
    return Scaffold(
      appBar: AppBar(
        title: Text(l.jobDetails, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      // The one primary action lives at the bottom, in the thumb zone.
      bottomNavigationBar: canQuote
          ? SafeArea(
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: BC.line))),
                child: PrimaryButton(
                  big: true,
                  busy: _sending,
                  key: const ValueKey('detailSend'),
                  onPressed: _canSend(job) ? _send : null,
                  icon: Icons.send_rounded,
                  label: _canSend(job) ? l.sendPrice(inr(_amount)) : l.quotePrice,
                ),
              ),
            )
          : null,
      body: job == null
          ? (_failed
              ? Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.wifi_off_rounded, size: 56, color: kInkMuted),
                    const SizedBox(height: 12),
                    Text(l.errorNetwork, textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    SecondaryButton(
                        label: l.retry,
                        icon: Icons.refresh_rounded,
                        expand: false,
                        onPressed: () {
                          setState(() => _failed = false);
                          _load();
                        }),
                  ]),
                )
              : const SkeletonList(count: 3, itemHeight: 130))
          : RefreshIndicator(color: BC.brand, onRefresh: _load, child: _body(context, l, lang, job)),
    );
  }

  bool _canQuote(Json job) {
    final myBid = job['my_bid'] as Json?;
    final isTeam = job['kind'] == 'team';
    final open = job['status'] == 'open' || job['status'] == 'bidding' || (isTeam && job['open_for_team'] == true);
    return open && !(myBid != null && myBid['status'] != 'pending');
  }

  Widget _stepBtn(String label, int delta, {required bool enabled, required String semantics}) => SizedBox(
        height: BC.tap,
        child: Semantics(
          button: true,
          enabled: enabled,
          label: semantics,
          excludeSemantics: true,
          onTap: enabled ? () => _nudge(delta) : null,
          child: OutlinedButton(
            onPressed: enabled ? () => _nudge(delta) : null,
            style: OutlinedButton.styleFrom(
                minimumSize: const Size(48, BC.tap), padding: const EdgeInsets.symmetric(horizontal: 8), side: const BorderSide(color: BC.brand, width: 1.5)),
            child: BtnLabel(label),
          ),
        ),
      );

  Widget _body(BuildContext context, L l, String lang, Json job) {
    final items = (job['work_items'] as List).cast<Json>();
    final myBid = job['my_bid'] as Json?;
    final isTeam = job['kind'] == 'team';
    final open = job['status'] == 'open' || job['status'] == 'bidding' || (isTeam && job['open_for_team'] == true);
    final myItem = job['my_item'] as Json?;
    final adv = !isTeam && job['advance_pct'] is num; // payment v3: 25% via BuildCrew, the rest directly from the customer
    final where = '${job['address']}${job['distance_km'] != null ? ' · ${l.kmAway((job['distance_km'] as num).toStringAsFixed(1))}' : ''}';
    final direct = (job['direct'] as Map?)?.cast<String, dynamic>();
    final stacked = bigText(context, 1.2);
    final tradeCodes = [for (final it in items) '${it['trade']}'].toSet().toList();
    final tradeInk = Color.lerp(TradeStyle.of(tradeCodes.isEmpty ? '' : tradeCodes.first).color, BC.ink, 0.3)!;
    final lowest = lowestQuote(job);
    final floor = minWageFloor(job);
    final blocked = quoteBlock(job, _amount) == QuoteBlock.belowMin;
    final field = MediaQuery.withClampedTextScaling(maxScaleFactor: 1.2, child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(color: BC.bg, borderRadius: BorderRadius.circular(BC.r), border: Border.all(color: blocked ? BC.danger : BC.brand, width: 1.5)),
      child: Row(children: [
        ExcludeSemantics(child: Text('₹', style: context.tt.headlineSmall!.copyWith(color: BC.inkSoft))),
        const SizedBox(width: 4),
        Expanded(
          child: Semantics(
            label: isTeam ? l.teamYourDaily : l.yourPrice,
            child: TextField(
            key: const ValueKey('detailPrice'),
            controller: _price,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(7)],
            style: context.tt.displayLarge!.copyWith(fontSize: 28, fontFeatures: BC.tabular), // fits ₹99,999 between the ±50 buttons on a 320dp phone
            decoration: InputDecoration(border: InputBorder.none, enabledBorder: InputBorder.none, focusedBorder: InputBorder.none,
                filled: false, hintText: l.fxTypePrice, hintMaxLines: 1,
                hintStyle: context.tt.titleMedium!.copyWith(color: BC.inkMuted, fontWeight: FontWeight.w600)),
            onChanged: (_) => setState(() {}),
          ),
          ),
        ),
      ]),
    ));
    final minus = _stepBtn('−₹$_step', -_step, enabled: _amount != null && _amount! > lowest, semantics: l.i2PriceDown(_step));
    final plus = _stepBtn('+₹$_step', _step, enabled: true, semantics: l.i2PriceUp(_step));
    return ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
      if (direct != null && open) ...[
        InfoBanner(
          icon: Icons.favorite_rounded,
          color: BC.brandDark,
          text: l.directWantsYou(widget.state.user?.name?.split(' ').first ?? '', '${direct['customer_name'] ?? ''}'),
        ),
        const SizedBox(height: 12),
      ],
      if (job['urgent'] == true && open) ...[
        const Align(alignment: AlignmentDirectional.centerStart, child: UrgentBadge()),
        const SizedBox(height: 8),
        InfoBanner(icon: Icons.bolt_rounded, color: BC.danger, text: l.f1UrgentWorkerNote),
        if (job['quote_expires_at'] != null && myBid != null && myBid['status'] == 'pending') ...[
          const SizedBox(height: 8),
          QuoteExpiry(expiresAt: job['quote_expires_at'] as String?, worker: true),
        ],
        const SizedBox(height: 12),
      ],
      // design pass (fx7: no fair price): what work it is first ("🔧 Plumber · Mason"), then the summary, where / when,
      // the labelled Save / Not interested buttons, the bonus
      if (tradeCodes.isNotEmpty)
        Padding(
          key: const ValueKey('detailTrades'),
          padding: const EdgeInsets.fromLTRB(2, 0, 2, 8),
          child: Row(children: [
            Icon(TradeStyle.of(tradeCodes.first).icon, size: 20, color: tradeInk),
            const SizedBox(width: 6),
            Expanded(
              child: Text(tradeCodes.map((t) => tradeLabel(l, t)).join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, height: 1.35, color: tradeInk)),
            ),
          ]),
        ),
      // AI job summary, in the worker's language, with a speaker button (the customer's voice note stays in the work card below)
      for (final it in items)
        if (it['ai'] is Map) ...[
          AiSummaryCard(ai: (it['ai'] as Map).cast<String, dynamic>(), uiLang: lang, index: items.length > 1 ? it['index'] as int : null),
          const SizedBox(height: 12),
        ],
      AppCard(
        key: const ValueKey('detailMeta'),
        padding: const EdgeInsets.fromLTRB(BC.pad, 12, 8, BC.pad),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.place_rounded, color: BC.brand, size: 22),
            const SizedBox(width: 8),
            Expanded(child: Text(where, maxLines: 3, overflow: TextOverflow.ellipsis, style: context.tt.titleMedium)),
            ReadButton(text: _speech(l, job), lang: lang),
          ]),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Wrap(spacing: 16, runSpacing: 4, children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.event_rounded, color: kInkMuted, size: 18),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(scheduleText(l, job['scheduled_for'] as String?, job['time_slot'] as String?) ?? l.startsOn(humanDate(l, job['start_date'] as String?) ?? ''),
                      maxLines: 2, overflow: TextOverflow.ellipsis, style: BC.subtle),
                ),
              ]),
              Row(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.gavel_rounded, color: kInkMuted, size: 18),
                const SizedBox(width: 6),
                Flexible(child: Text(l.quotesSoFar(job['bid_count'] as int), maxLines: 2, overflow: TextOverflow.ellipsis, style: BC.subtle)),
              ]),
            ]),
          ),
        ]),
      ),
      const SizedBox(height: 12),
      // Save for later / Not interested: labelled buttons (they used to be bare icons in the app bar). Only for jobs still
      // on offer and not a "hire again" request (those are declined from the To-do list).
      if (job['direct'] == null && _canQuote(job) && myBid == null) ...[
        Row(children: [
          Expanded(
            child: _ToolButton(
              key: const ValueKey('detailSave'),
              icon: job['saved'] == true ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
              label: job['saved'] == true ? l.dsSaved : l.i2SaveLater,
              semantics: job['saved'] == true ? l.i2RemoveSaved : l.i2SaveLater,
              active: job['saved'] == true,
              onPressed: _toggleSave,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _ToolButton(
              key: const ValueKey('detailHide'),
              icon: Icons.visibility_off_outlined,
              label: l.i2NotInterested,
              semantics: l.i2NotInterested,
              onPressed: _hide,
            ),
          ),
        ]),
        const SizedBox(height: 12),
      ],
      // wk5: homeowner job -> the visit bonus, big and green, before he quotes
      if (adv && ((job['visit_bonus_inr'] as num?) ?? 0) > 0) ...[
        BonusStrip(max: job['visit_bonus_inr'] as num),
        const SizedBox(height: 12),
      ],
      if (myBid != null && myBid['status'] == 'pending' && myBid['job_changed'] == true) ...[
        const JobChangedNote(), // the customer edited the job after this quote: update the price or withdraw it
        const SizedBox(height: 12),
      ],
      if (job['customer_summary'] is Map) ...[
        CustomerChip(summary: (job['customer_summary'] as Map).cast<String, dynamic>()),
        const SizedBox(height: 12),
      ],
      // Area only (soft circle) until hired; exact pin + directions once the job is yours. fx7: before that, the ride
      // to the area ("🛵 6.2 km · about 18 min by bike"), the road line on the map and Directions to the area centre.
      if (open && myBid?['status'] != 'accepted' && _travel != null) ...[
        TravelLine(estimate: _travel!),
        const SizedBox(height: 8),
      ],
      Builder(builder: (_) {
        final hired = myBid?['status'] == 'accepted';
        final lat = (job['lat'] as num).toDouble(), lng = (job['lng'] as num).toDouble();
        final origin = travelOrigin(job);
        return JobMap(
          key: const ValueKey('detailMap'),
          lat: lat,
          lng: lng,
          exact: hired,
          me: origin == null ? null : (origin.$1, origin.$2),
          route: hired ? null : _travel?.route?.points,
          height: 180,
          onDirections: hired
              ? () => LocationService.directions(lat, lng)
              : (open ? () => openAreaDirections(context, lat, lng) : null),
        );
      }),
      const SizedBox(height: 16),
      if (isTeam) ...[
        TeamNeedsBanner(team: job['team'] as Map?, trades: [if (myItem != null) myItem['trade'] as String], max: 6),
        const SizedBox(height: 16),
      ],
      for (final it in items) ...[
        WorkItemView(item: it, lang: lang),
        const SizedBox(height: 16),
      ],
      // "Cash payment" / "Insured job" tags, then the no-commission promise with the worker's own number
      if (job['cash_payment'] == true || job['insured'] == true) ...[MoneyTags.of(job), const SizedBox(height: 12)],
      if (myBid != null && myBid['status'] == 'accepted') ...[
        const PriceLockedLine(),
        const SizedBox(height: 10),
        if (adv)
          WorkerSplitBanner(price: myBid['price_inr'] as num, advancePct: (job['advance_pct'] as num).toInt(), visitBonus: (job['visit_bonus_inr'] as num?) ?? 0)
        else
          YouGet100Banner(amount: (myBid['price_inr'] as num) * (isTeam ? ((myItem?['days'] as num?) ?? 1) : 1)),
        const SizedBox(height: 12),
      ] else if (open && (_amount ?? 0) >= 100) ...[
        if (adv)
          WorkerSplitBanner(price: _amount!, advancePct: (job['advance_pct'] as num).toInt(), visitBonus: (job['visit_bonus_inr'] as num?) ?? 0)
        else
          YouGet100Banner(amount: _amount! * (isTeam ? ((myItem?['days'] as num?) ?? 1) : 1)),
        const SizedBox(height: 12),
      ] else if (open && adv) ...[
        WorkerSplitBanner(advancePct: (job['advance_pct'] as num).toInt(), visitBonus: (job['visit_bonus_inr'] as num?) ?? 0),
        const SizedBox(height: 12),
      ],
      // payment v3: most of the money comes straight from the customer - ask for a UPI ID when there is none
      if (adv && job['has_upi'] == false) ...[
        AddUpiNudge(state: widget.state, onSaved: _load),
        const SizedBox(height: 12),
      ],
      if (myBid != null && myBid['status'] != 'pending')
        Align(
          alignment: Alignment.centerLeft,
          child: StatusPill(
              label: myBid['status'] == 'accepted' ? l.bidAccepted : l.bidNotSelected,
              color: myBid['status'] == 'accepted' ? BC.money : BC.closed,
              bg: myBid['status'] == 'accepted' ? BC.moneySoft : BC.closedSoft),
        )
      else if (open)
        AppCard(
          padding: const EdgeInsets.all(BC.padLg),
          shadow: true,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            // Team job: one tap accepts the contractor's daily wage; or quote your own daily rate below.
            if (isTeam && myItem != null && myBid == null) ...[
              PrimaryButton(
                big: true,
                busy: _sending,
                icon: Icons.group_add_rounded,
                label: l.teamJoinAt(inr(myItem['daily_wage_inr'] as num)),
                onPressed: () {
                  _price.text = '${(myItem['daily_wage_inr'] as num).round()}';
                  _send();
                },
              ),
              const SizedBox(height: 4),
              Text(l.teamJoinSub(myItem['days'] as int, inr((myItem['daily_wage_inr'] as num) * (myItem['days'] as int))), style: BC.subtle),
              const Divider(height: 28),
            ],
            Row(children: [
              const Icon(Icons.currency_rupee_rounded, color: BC.brand),
              const SizedBox(width: 6),
              Expanded(child: Text(isTeam ? l.teamYourDaily : (myBid == null ? l.yourPrice : l.updateYourPrice), style: context.tt.titleLarge)),
            ]),
            const SizedBox(height: 12),
            if (stacked) ...[
              field,
              const SizedBox(height: 8),
              Row(children: [Expanded(child: minus), const SizedBox(width: 8), Expanded(child: plus)]),
            ] else
              Row(children: [Expanded(flex: 3, child: minus), const SizedBox(width: 8), Expanded(flex: 5, child: field), const SizedBox(width: 8), Expanded(flex: 3, child: plus)]),
            // fx7: below the minimum wage = a short red line and Send stays off (the same rule as the quick sheet)
            if (blocked && floor != null) ...[
              const SizedBox(height: 8),
              MinPriceLine(key: const ValueKey('detailBelowMin'), amount: floor),
            ],
            const SizedBox(height: 10),
            VoiceAmountButton(lang: lang, onAmount: (n) => setState(() => _price.text = '$n')),
            if (myBid != null) ...[
              const SizedBox(height: 6),
              SecondaryButton(
                onPressed: () => openChat(context, widget.state, jobId: widget.jobId, withUser: job['customer_id'] as String? ?? '', title: l.chatWithCustomer),
                icon: Icons.chat_bubble_outline_rounded,
                label: l.chatWithCustomer,
              ),
            ],
          ]),
        )
      else
        Align(alignment: Alignment.centerLeft, child: StatusPill(label: l.jobClosedMsg, color: BC.closed, bg: BC.closedSoft)),
    ]);
  }
}

/// A labelled 48 dp outlined button for the job screen's tools (Save for later / Not interested).
class _ToolButton extends StatelessWidget {
  const _ToolButton({super.key, required this.icon, required this.label, required this.semantics, required this.onPressed, this.active = false});
  final IconData icon;
  final String label, semantics;
  final VoidCallback onPressed;
  final bool active;
  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: semantics,
        excludeSemantics: true,
        onTap: onPressed,
        child: OutlinedButton.icon(
          onPressed: onPressed,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(48, 48),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            foregroundColor: active ? BC.brandDark : BC.ink,
            backgroundColor: active ? BC.brandSoft : Colors.white,
            side: BorderSide(color: active ? BC.brand : BC.line, width: 1.5),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(BC.rSm)),
          ),
          icon: Icon(icon, size: 20),
          label: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, height: 1.25)),
        ),
      );
}

/// One work card: number + trade, gallery, translated text, audio player.
class WorkItemView extends StatefulWidget {
  const WorkItemView({super.key, required this.item, required this.lang});
  final Json item;
  final String lang;
  @override
  State<WorkItemView> createState() => _WorkItemViewState();
}

class _WorkItemViewState extends State<WorkItemView> {
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final it = widget.item;
    final audio = it['audio'] as Map?;
    final photos = (it['photos'] as List).cast<String>();
    final s = TradeStyle.of(it['trade'] as String);
    final fromLang = it['original_language'] as String?;
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            decoration: BoxDecoration(color: BC.ink, borderRadius: BorderRadius.circular(8)),
            child: Text(l.workN(it['index'] as int), maxLines: 1, style: context.tt.labelLarge!.copyWith(color: Colors.white)),
          ),
          const SizedBox(width: 10),
          Icon(s.icon, color: s.color, size: 22),
          const SizedBox(width: 6),
          Expanded(
            child: Text(tradeLabel(l, it['trade'] as String),
                maxLines: 2, overflow: TextOverflow.ellipsis, style: context.tt.titleMedium!.copyWith(color: s.color)),
          ),
          ReadButton(text: '${tradeLabel(l, it['trade'] as String)}. ${it['text'] ?? ''}', lang: widget.lang, size: 36),
        ]),
        const SizedBox(height: 12),
        if (photos.isNotEmpty) ...[PhotoGallery(photos: photos), const SizedBox(height: 12)],
        if (it['text'] != null) ...[
          Text(it['text'] as String, style: context.tt.bodyLarge),
          if (it['translated'] == true && fromLang != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(l.translatedFrom(nativeName(fromLang)), style: BC.caption.copyWith(color: kInkMuted)),
            ),
          const SizedBox(height: 12),
        ],
        if (audio != null) ...[
          AudioPlayerCard(
            url: audio['url'] as String,
            durationSec: (audio['duration_sec'] as num).toInt(),
            sizeKb: (audio['size_kb'] as num?)?.toInt(),
            label: it['translated'] == true && fromLang != null ? l.listenIn(nativeName(fromLang)) : l.customerVoiceNote,
          ),
        ],
      ]),
    );
  }
}
