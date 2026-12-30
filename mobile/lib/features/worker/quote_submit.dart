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

/// The starting price: his earlier quote, else the fair median rounded to ₹50 (never below the minimum wage for the
/// job). Null when there is nothing to suggest (team jobs start from the contractor's daily wage instead).
int? suggestedQuote(Json job) {
  final myBid = job['my_bid'] as Map?;
  if (myBid != null && myBid['price_inr'] is num) return (myBid['price_inr'] as num).round();
  if (job['kind'] == 'team') return null;
  final fr = job['fair_range'];
  if (fr is! Map || fr['median'] is! num) return null;
  var p = ((fr['median'] as num).toDouble() / quoteStep).round() * quoteStep;
  final floor = minWageFloor(job);
  if (floor != null && p < floor) p = (floor / quoteStep).ceil() * quoteStep;
  return p < minQuoteInr ? minQuoteInr : p;
}

/// Minimum wage for the estimated days of this job (`fair_range.min_wage_total`), or null when unknown.
int? minWageFloor(Json job) {
  final fr = job['fair_range'];
  final v = fr is Map ? fr['min_wage_total'] : null;
  return v is num && v > 0 ? v.ceil() : null;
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
