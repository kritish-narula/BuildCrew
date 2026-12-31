import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart' show Json;

/// Worker feed helpers (owner request "feed"): which jobs are NEW, how fresh they are (time chip, section labels) and
/// which jobs the quick "Send price" sheet can quote without the full job screen. The order is FeedFilters.apply alone
/// (newest first by default; fix6: quoted jobs no longer sink, opened jobs never move). fx7: no fair price anywhere.

/// Jobs the worker has already opened (job detail) or quoted, kept on the phone so the bright "NEW" badge goes away.
/// In memory after the first [load]; every [mark] is written through to SharedPreferences (best effort).
class SeenJobs {
  SeenJobs._();

  static const prefsKey = 'feed_seen_jobs_v1';

  /// Oldest ids are dropped beyond this (a worker sees a few jobs a day; the badge only matters for 24 h anyway).
  static const cap = 300;

  static final List<String> _ids = [];
  static bool _loaded = false;

  static bool contains(String id) => _ids.contains(id);

  /// Reads the saved ids once per app run. Safe to call often.
  static Future<void> load() async {
    if (_loaded) return;
    try {
      final saved = (await SharedPreferences.getInstance()).getStringList(prefsKey) ?? const <String>[];
      for (final id in saved) {
        if (!_ids.contains(id)) _ids.add(id);
      }
    } catch (_) {/* an unreadable store only means every recent job shows as NEW once more */}
    _loaded = true;
  }

  /// Marks [id] as seen right away (in memory) and saves it.
  static Future<void> mark(String id) async {
    if (id.isEmpty) return;
    _ids.remove(id);
    _ids.add(id);
    while (_ids.length > cap) {
      _ids.removeAt(0);
    }
    try {
      await (await SharedPreferences.getInstance()).setStringList(prefsKey, List<String>.of(_ids));
    } catch (_) {/* best effort */}
  }

  /// Forgets everything (tests, sign-out of a shared phone).
  static Future<void> clear() async {
    _ids.clear();
    _loaded = false;
    try {
      await (await SharedPreferences.getInstance()).remove(prefsKey);
    } catch (_) {}
  }
}

/// How long a posted job can count as "new" (once he has opened it, only [newJobMinWindow]).
const newJobWindow = Duration(hours: 24);

/// fx7 (owner): a job shows NEW for at least its first 3 minutes, even after he opened it.
const newJobMinWindow = Duration(minutes: 3);

/// How old the job is at [now] (a clock a little behind the server gives a small negative age: treated as zero).
Duration? jobAge(Json j, {DateTime? now}) {
  final posted = DateTime.tryParse('${j['posted_at'] ?? ''}');
  if (posted == null) return null;
  final age = (now ?? DateTime.now()).difference(posted.toLocal());
  return age.isNegative ? Duration.zero : age;
}

/// NEW badge (fx7): never once he has sent a price; always in the first 3 minutes after posting (opening it does not
/// hide it then); after that until he opens it, for at most 24 h. Uses the current time on every rebuild, so the 4 s
/// feed poll flips it without a manual refresh.
bool isNewJob(Json j, {DateTime? now}) {
  if (j['already_bid'] == true) return false;
  final id = '${j['id'] ?? ''}';
  if (id.isEmpty) return false;
  final age = jobAge(j, now: now);
  if (age == null || age >= newJobWindow) return false;
  if (age < newJobMinWindow) return true;
  return !SeenJobs.contains(id);
}

/// How fresh a job is, for the time chip colour on the card: < 15 min hot, < 1 h recent, older muted.
enum JobFreshness { hot, recent, old }

JobFreshness freshness(Duration age) =>
    age < const Duration(minutes: 15) ? JobFreshness.hot : (age < const Duration(hours: 1) ? JobFreshness.recent : JobFreshness.old);

/// The section a job falls in on the newest-first feed: "Just now" (< 1 h), "Earlier today", "Yesterday", "Older".
enum FeedBucket { justNow, today, yesterday, older }

FeedBucket feedBucket(DateTime posted, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final p = posted.toLocal();
  if (n.difference(p) < const Duration(hours: 1)) return FeedBucket.justNow;
  final days = DateTime(n.year, n.month, n.day).difference(DateTime(p.year, p.month, p.day)).inDays;
  if (days <= 0) return FeedBucket.today;
  if (days == 1) return FeedBucket.yesterday;
  return FeedBucket.older;
}

/// Jobs the quick sheet cannot price well: team sites (daily wage per trade line), several work cards ("your price for
/// all the work" needs every card read) and "hire again" requests (they have their own banner and Decline). These open
/// the full job screen instead.
bool needsFullDetail(Json feedJob) =>
    feedJob['kind'] == 'team' || ((feedJob['work_count'] as num?) ?? 1) > 1 || feedJob['direct'] != null;
