import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/ai_summary.dart';
import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/feat1_widgets.dart';
import '../../widgets/media.dart';
import '../../widgets/posted_time.dart';
import '../../widgets/travel.dart';
import '../../widgets/wk5_widgets.dart';
import 'quote_submit.dart';

/// What the quick sheet ended with: the price went out (or was queued offline), or the worker asked for the full job.
enum QuickQuoteResult { sent, openFull }

/// "Send price" right from the feed (owner request "feed"): the job summary, small photos, the voice note, the price
/// field (fx7: empty with "Type your price" unless he quoted this job before; no estimated / fair price anywhere),
/// −₹100 / +₹100 and one big "Send price ₹X". Sending uses [submitQuote], the job screen's own path. A price below the
/// minimum wage for the job shows "Minimum ₹X for this work" and cannot be sent (the job screen has the same rule).
/// Only for single-card homeowner jobs: see `needsFullDetail`.
Future<QuickQuoteResult?> showQuickQuoteSheet(BuildContext context, AppState state, Json feedJob) => showModalBottomSheet<QuickQuoteResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: Colors.white,
      builder: (c) => QuickQuoteSheet(state: state, feedJob: feedJob),
    );

class QuickQuoteSheet extends StatefulWidget {
  const QuickQuoteSheet({super.key, required this.state, required this.feedJob});
  final AppState state;

  /// The feed card's JSON (summary, trades, locality, posted time); the full job is loaded for photos, voice and price.
  final Json feedJob;
  @override
  State<QuickQuoteSheet> createState() => _QuickQuoteSheetState();
}

class _QuickQuoteSheetState extends State<QuickQuoteSheet> {
  final _price = TextEditingController();
  Json? _job;
  bool _failed = false;
  bool _sending = false;
  TravelEstimate? _travel; // fx7: "6.2 km · about 18 min by bike"

  String get _id => '${widget.feedJob['id']}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _price.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final j = await widget.state.api.workerJob(_id);
      if (!mounted) return;
      final start = suggestedQuote(j);
      if (start != null && _price.text.isEmpty) _price.text = '$start';
      setState(() {
        _job = j;
        _failed = false;
        _travel = quickTravel(j);
      });
      fetchTravel(j).then((t) {
        if (mounted && t != null) setState(() => _travel = t);
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  int? get _amount => int.tryParse(_price.text.replaceAll(RegExp(r'[^0-9]'), ''));

  bool _open(Json job) {
    final myBid = job['my_bid'] as Map?;
    final open = job['status'] == 'open' || job['status'] == 'bidding';
    return open && !(myBid != null && myBid['status'] != 'pending');
  }

  /// Below the minimum wage for the work: the red line shows and Send stays off.
  bool _belowFloor(Json job) => quoteBlock(job, _amount) == QuoteBlock.belowMin;

  void _nudge(int delta) {
    tapFeedback();
    final job = _job;
    final next = nudgePrice(_amount, delta, job == null ? minQuoteInr : lowestQuote(job));
    setState(() => _price.text = '$next');
  }

  Future<void> _send() async {
    final job = _job;
    final amt = _amount;
    if (job == null || _sending || quoteBlock(job, amt) != null) return;
    setState(() => _sending = true);
    try {
      final ok = await submitQuote(context, _id, amt);
      if (ok && mounted) Navigator.of(context).pop(QuickQuoteResult.sent);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Widget _stepBtn(String label, int delta, {required bool enabled, required String semantics, required Key key}) => SizedBox(
        height: BC.tap,
        child: Semantics(
          button: true,
          enabled: enabled,
          label: semantics,
          excludeSemantics: true,
          onTap: enabled ? () => _nudge(delta) : null,
          child: OutlinedButton(
            key: key,
            onPressed: enabled ? () => _nudge(delta) : null,
            style: OutlinedButton.styleFrom(
                minimumSize: const Size(48, BC.tap), padding: const EdgeInsets.symmetric(horizontal: 8), side: const BorderSide(color: BC.brand, width: 1.5)),
            child: BtnLabel(label),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final lang = widget.state.language ?? 'hi';
    final f = widget.feedJob;
    final job = _job;
    final trades = [for (final t in (f['trades'] as List?) ?? const []) t is Map ? '${t['code']}' : '$t'];
    final ai = f['ai'] is Map ? (f['ai'] as Map).cast<String, dynamic>() : null;
    final items = job == null ? const <Json>[] : ((job['work_items'] as List?) ?? const []).cast<Json>();
    final item = items.isEmpty ? null : items.first;
    final aiText = ai == null ? '' : AiSummary.textFor(ai, lang).trim();
    final summary = aiText.isNotEmpty ? aiText : ((item?['text'] as String?) ?? trades.map((t) => tradeLabel(l, t)).join(', '));
    final dist = f['distance_km'] as num?;
    final where = '${f['locality'] ?? ''}${dist != null ? ' · ${l.kmAway(dist.toStringAsFixed(1))}' : ''}';
    final posted = DateTime.tryParse('${f['posted_at'] ?? ''}');
    final ago = posted == null ? '' : postedAgo(l, posted);
    final bonus = f['kind'] != 'team' ? ((f['visit_bonus_inr'] as num?) ?? maxBonusInr()) : 0;
    final photos = ((item?['photos'] as List?) ?? const []).cast<String>();
    final audio = item?['audio'] as Map?;
    final amt = _amount;
    final floor = job == null ? null : minWageFloor(job);
    final blocked = job != null && _belowFloor(job);
    final canSend = job != null && _open(job) && quoteBlock(job, amt) == null;
    final lowest = job == null ? minQuoteInr : lowestQuote(job);

    final field = MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: BC.bg, borderRadius: BorderRadius.circular(BC.r), border: Border.all(color: blocked ? BC.danger : BC.brand, width: 1.5)),
        child: Row(children: [
          ExcludeSemantics(child: Text('₹', style: context.tt.headlineSmall!.copyWith(color: BC.inkSoft))),
          const SizedBox(width: 4),
          Expanded(
            child: Semantics(
              label: l.yourPrice,
              child: TextField(
                key: const ValueKey('quickPrice'),
                controller: _price,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(7)],
                style: context.tt.displayLarge!.copyWith(fontSize: 28, fontFeatures: BC.tabular),
                decoration: InputDecoration(border: InputBorder.none, enabledBorder: InputBorder.none, focusedBorder: InputBorder.none,
                    filled: false, hintText: l.fxTypePrice, hintMaxLines: 1,
                    hintStyle: context.tt.titleMedium!.copyWith(color: BC.inkMuted, fontWeight: FontWeight.w600)),
                onChanged: (_) => setState(() {}),
              ),
            ),
          ),
        ]),
      ),
    );
    final minus = _stepBtn('−₹$quickQuoteStep', -quickQuoteStep,
        enabled: amt != null && amt > lowest, semantics: l.i2PriceDown(quickQuoteStep), key: const ValueKey('quickMinus'));
    final plus = _stepBtn('+₹$quickQuoteStep', quickQuoteStep, enabled: true, semantics: l.i2PriceUp(quickQuoteStep), key: const ValueKey('quickPlus'));

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SingleChildScrollView(
          key: const ValueKey('quickQuoteSheet'),
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text(l.quotePrice, maxLines: 2, overflow: TextOverflow.ellipsis, style: context.tt.headlineSmall)),
              ReadButton(text: l.feedJobSpeech(summary, where, ago), lang: lang),
            ]),
            const SizedBox(height: 4),
            Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
              for (final t in trades) TradeChip(t),
              if (bonus > 0) BonusPill(amount: bonus),
            ]),
            const SizedBox(height: 8),
            Text(summary, maxLines: 4, overflow: TextOverflow.ellipsis, style: context.tt.titleMedium!.copyWith(fontWeight: FontWeight.w700, height: 1.3)),
            const SizedBox(height: 2),
            Text([where, if (ago.isNotEmpty) ago].join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis, style: BC.subtle),
            if (_travel != null) ...[const SizedBox(height: 6), TravelLine(estimate: _travel!, compact: true)],
            const SizedBox(height: 12),
            if (job == null && !_failed)
              const SizedBox(height: 120, child: Center(child: CircularProgressIndicator(color: BC.brand)))
            else if (job == null)
              Column(mainAxisSize: MainAxisSize.min, children: [
                Text(l.errorNetwork, textAlign: TextAlign.center),
                const SizedBox(height: 8),
                SecondaryButton(
                    label: l.retry,
                    icon: Icons.refresh_rounded,
                    expand: false,
                    onPressed: () {
                      setState(() => _failed = false);
                      _load();
                    }),
              ])
            else ...[
              if (photos.isNotEmpty) ...[PhotoGallery(photos: photos, height: 120), const SizedBox(height: 10)],
              if (audio != null && audio['url'] is String) ...[
                AudioPlayerCard(
                  url: audio['url'] as String,
                  durationSec: ((audio['duration_sec'] as num?) ?? 0).toInt(),
                  sizeKb: (audio['size_kb'] as num?)?.toInt(),
                  label: l.customerVoiceNote,
                ),
                const SizedBox(height: 10),
              ],
              if (job['customer_summary'] is Map) ...[
                CustomerChip(summary: (job['customer_summary'] as Map).cast<String, dynamic>(), compact: true),
                const SizedBox(height: 10),
              ],
              if (_open(job)) ...[
                Text(l.yourPrice, style: context.tt.titleMedium!.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                if (bigText(context, 1.2)) ...[
                  field,
                  const SizedBox(height: 8),
                  Row(children: [Expanded(child: minus), const SizedBox(width: 8), Expanded(child: plus)]),
                ] else
                  Row(children: [Expanded(flex: 3, child: minus), const SizedBox(width: 8), Expanded(flex: 5, child: field), const SizedBox(width: 8), Expanded(flex: 3, child: plus)]),
                if (blocked && floor != null) ...[
                  const SizedBox(height: 8),
                  MinPriceLine(key: const ValueKey('quickBelowMin'), amount: floor),
                ],
                const SizedBox(height: 12),
                PrimaryButton(
                  key: const ValueKey('quickSend'),
                  big: true,
                  busy: _sending,
                  icon: Icons.send_rounded,
                  label: canSend && amt != null ? l.sendPrice(inr(amt)) : l.quotePrice,
                  onPressed: canSend ? _send : null,
                ),
              ] else
                Align(alignment: Alignment.centerLeft, child: StatusPill(label: l.jobClosedMsg, color: BC.closed, bg: BC.closedSoft)),
            ],
            const SizedBox(height: 4),
            TextButton(
              key: const ValueKey('quickFull'),
              onPressed: () => Navigator.of(context).pop(QuickQuoteResult.openFull),
              style: TextButton.styleFrom(foregroundColor: BC.brandDark, minimumSize: const Size(48, 48)),
              child: Text(l.feedSeeFull, maxLines: 2, textAlign: TextAlign.center),
            ),
          ]),
        ),
      ),
    );
  }
}
