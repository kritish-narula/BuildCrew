import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api.dart';
import '../../core/feed_logic.dart';
import '../../core/outbox.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/media.dart';

/// The ONE way a worker's price is sent, used by the job screen and by the quick "Send price" sheet on the feed:
/// the same floor (₹100), the same offline-safe Outbox call (queued and retried without network, idempotent on its
/// client ref; the server checks job state, trade, team slots and re-quotes), the same "Price sent!" / "Saved, will
/// send" dialog and the same error message.

/// Lowest price the app or the server accepts (backend `flows.place_bid`, demo `placeBid`).
const minQuoteInr = 100;

/// Price steps of the job screen (±₹50) and of the quick sheet (±₹100).
const quoteStep = 50;
const quickQuoteStep = 100;

/// The starting price: ONLY his own earlier quote for this job (fx7, owner: no estimated price anywhere in the app, and
/// a prefilled "suggestion" would silently reveal one). Null = the field starts empty with "Type your price".
int? suggestedQuote(Json job) {
  final myBid = job['my_bid'] as Map?;
  if (myBid != null && myBid['price_inr'] is num) return (myBid['price_inr'] as num).round();
  return null;
}

/// The legal minimum wage for this job (the server's `min_price_inr`; older servers: `fair_range.min_wage_total`), or
/// null when unknown. A price below it cannot be sent (quick sheet and job screen alike).
int? minWageFloor(Json job) {
  final v = job['min_price_inr'];
  if (v is num && v > 0) return v.ceil();
  final fr = job['fair_range'];
  final old = fr is Map ? fr['min_wage_total'] : null;
  return old is num && old > 0 ? old.ceil() : null;
}

/// The lowest price the worker may send for [job]: the minimum wage when known, never under [minQuoteInr].
int lowestQuote(Json job) {
  final f = minWageFloor(job);
  return f != null && f > minQuoteInr ? f : minQuoteInr;
}

/// −/+ on the price field: from empty, + starts at the first step (never below [lowest]); − never goes below [lowest].
int nudgePrice(int? current, int delta, int lowest) {
  if (current == null || current <= 0) return delta > 0 ? (delta < lowest ? lowest : delta) : lowest;
  final next = current + delta;
  return next < lowest ? lowest : (next > 9999999 ? 9999999 : next);
}

/// Why [amount] cannot be sent for [job]: null = it can; `empty` = nothing typed yet / under ₹100; `belowMin` = under
/// the minimum wage for the work.
enum QuoteBlock { empty, belowMin }

QuoteBlock? quoteBlock(Json job, int? amount) {
  if (amount == null || amount < minQuoteInr) return QuoteBlock.empty;
  final f = minWageFloor(job);
  if (f != null && amount < f) return QuoteBlock.belowMin;
  return null;
}

/// Sends [amount] for [jobId] and shows the confirmation. Returns true when it was sent or queued for sending.
/// Shows the error and returns false otherwise. Never sends below [minQuoteInr].
Future<bool> submitQuote(BuildContext context, String jobId, int? amount) async {
  final l = L.of(context);
  if (amount == null || amount < minQuoteInr) return false;
  try {
    final sent = await Outbox.instance.bid(jobId, amount);
    unawaited(SeenJobs.mark(jobId)); // a quoted job is never "NEW" again
    if (!context.mounted) return true;
    HapticFeedback.mediumImpact();
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        key: const ValueKey('quoteSentDialog'),
        icon: Icon(sent ? Icons.check_circle_rounded : Icons.cloud_upload_rounded, color: sent ? BC.money : BC.pending, size: 64),
        title: Text(sent ? l.bidSent(inr(amount)) : l.bidSavedOffline, textAlign: TextAlign.center),
        content: Text(sent ? l.bidSentSub : l.bidSavedOfflineSub, textAlign: TextAlign.center),
        actions: [PrimaryButton(onPressed: () => Navigator.pop(c), label: l.ok)],
      ),
    );
    return true;
  } catch (e) {
    if (context.mounted) showError(context, e);
    return false;
  }
}

/// The short red line under the price field: "Minimum ₹720 for this work" (quick sheet and job screen). No range.
class MinPriceLine extends StatelessWidget {
  const MinPriceLine({super.key, required this.amount});
  final int amount;
  @override
  Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.error_outline_rounded, size: 20, color: BC.danger),
        const SizedBox(width: 6),
        Expanded(
          child: Text(L.of(context).fxMinPriceLine(inr(amount)),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, height: 1.35, color: BC.danger)),
        ),
      ]);
}
