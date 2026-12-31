import 'package:flutter/material.dart';

import '../core/feed_logic.dart';
import '../core/theme.dart';
import '../l10n/gen/app_localizations.dart';
import 'schedule.dart' show fmtDate;

/// fx7 (owner): the posted time is the first thing on every job card, so a worker sees at a glance which jobs just came
/// in. "just now" / "1 min ago" / "5 min ago" / "2 hr ago" / "yesterday" / "on 12 Dec", with real plurals in en/hi/hinglish.

/// The relative words alone ("5 min ago"); [now] defaults to the current time (every rebuild re-reads the clock).
String postedAgo(L l, DateTime posted, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final p = posted.toLocal();
  final age = n.difference(p);
  if (age < const Duration(minutes: 1)) return l.fxJustNow;
  if (age < const Duration(hours: 1)) return l.fxMinAgo(age.inMinutes);
  final days = DateTime(n.year, n.month, n.day).difference(DateTime(p.year, p.month, p.day)).inDays;
  if (age < const Duration(hours: 24) && days <= 1 && (days == 0 || age < const Duration(hours: 6))) return l.fxHrAgo(age.inHours);
  if (days <= 1) return l.fxYesterday;
  return l.fxOnDate(fmtDate(p.year == n.year ? 'd MMM' : 'd MMM yyyy', p));
}

/// "Posted 5 min ago" (the chip / read-aloud sentence).
String postedLine(L l, DateTime posted, {DateTime? now}) => l.fxPostedAgo(postedAgo(l, posted, now: now));

/// The time chip at the top of a job card: 🕒 + "Posted 5 min ago", bold. Under 15 minutes it is bright orange, under an
/// hour it is dark ink on a light chip, older jobs are muted grey.
class PostedChip extends StatelessWidget {
  const PostedChip({super.key, required this.posted, this.now});
  final DateTime posted;
  final DateTime? now;

  /// (text colour, background, border) for each freshness - public for the tests.
  static (Color, Color, Color?) colors(JobFreshness f) => switch (f) {
        JobFreshness.hot => (BC.brandDark, BC.brandSoft, BC.brand),
        JobFreshness.recent => (BC.ink, BC.closedSoft, null),
        JobFreshness.old => (BC.inkMuted, Colors.transparent, null),
      };

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final n = now ?? DateTime.now();
    final age = n.difference(posted.toLocal());
    final f = freshness(age.isNegative ? Duration.zero : age);
    final (fg, bg, border) = colors(f);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: f == JobFreshness.old ? 0 : 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: border == null ? null : Border.all(color: border, width: 1.2),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(f == JobFreshness.hot ? Icons.bolt_rounded : Icons.schedule_rounded, size: 16, color: fg),
        const SizedBox(width: 4),
        Flexible(
          child: Text(postedLine(l, posted, now: n),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 14, fontWeight: f == JobFreshness.old ? FontWeight.w600 : FontWeight.w800, height: 1.25, color: fg)),
        ),
      ]),
    );
  }
}

/// The thin section label on the newest-first feed when the list crosses a time bucket.
String feedBucketLabel(L l, FeedBucket b) => switch (b) {
      FeedBucket.justNow => l.fxBucketNow,
      FeedBucket.today => l.fxBucketToday,
      FeedBucket.yesterday => l.fxBucketYesterday,
      FeedBucket.older => l.fxBucketOlder,
    };

class FeedBucketHeader extends StatelessWidget {
  const FeedBucketHeader({super.key, required this.bucket});
  final FeedBucket bucket;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
        child: Row(children: [
          Flexible(
            child: Text(feedBucketLabel(L.of(context), bucket).toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: 0.6, height: 1.3, color: BC.inkSoft)),
          ),
          const SizedBox(width: 8),
          const Expanded(child: Divider(height: 1, thickness: 1, color: BC.line)),
        ]),
      );
}
