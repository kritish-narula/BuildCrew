import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart' show Json;

/// Worker feed helpers (owner request "feed"): which jobs are NEW, the order the cards are shown in, and which jobs the
/// quick "Send price" sheet can quote without the full job screen.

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

/// How long a posted job counts as "new".
const newJobWindow = Duration(hours: 24);

/// True for a job posted in the last 24 h that this worker has neither opened nor quoted.
bool isNewJob(Json j, {DateTime? now}) {
  if (j['already_bid'] == true) return false;
  final id = '${j['id'] ?? ''}';
  if (id.isEmpty || SeenJobs.contains(id)) return false;
  final posted = DateTime.tryParse('${j['posted_at'] ?? ''}');
  if (posted == null) return false;
  final age = (now ?? DateTime.now()).difference(posted.toLocal());
  return !age.isNegative ? age < newJobWindow : true; // a clock a little behind the server still counts as new
}

/// The feed order after the chips have filtered and sorted: jobs he has not quoted yet first (in the chosen order), the
/// ones he already sent a price for sink to the bottom (same relative order).
List<Json> quotedLast(List<Json> jobs) => [...jobs.where((j) => j['already_bid'] != true), ...jobs.where((j) => j['already_bid'] == true)];

/// Jobs the quick sheet cannot price well: team sites (daily wage per trade line), several work cards ("your price for
/// all the work" needs every card read) and "hire again" requests (they have their own banner and Decline). These open
/// the full job screen instead.
bool needsFullDetail(Json feedJob) =>
    feedJob['kind'] == 'team' || ((feedJob['work_count'] as num?) ?? 1) > 1 || feedJob['direct'] != null;

/// The fair price range a feed card shows ("Fair ₹1,100 – ₹1,750"): the same level-scaled range the job screen and the
/// quick sheet show (feed `fair_low_inr` / `fair_high_inr`, or a `fair_range` map with `low` / `high`). Null when the
/// feed did not send one (team jobs, older servers): the card then shows no fair price.
(num, num)? feedFairRange(Json j) {
  final fr = j['fair_range'];
  final low = (j['fair_low_inr'] as num?) ?? (fr is Map ? fr['low'] as num? : null);
  final high = (j['fair_high_inr'] as num?) ?? (fr is Map ? fr['high'] as num? : null);
  if (low == null || high == null || low <= 0 || high < low) return null;
  return (low, high);
}
