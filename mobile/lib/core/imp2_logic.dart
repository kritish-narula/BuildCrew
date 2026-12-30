import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart' show Json;

/// Grey text/icons that must stay readable: `BC.inkFaint` (#A8A29E) is only ~2.5:1 on white, this one is ~5.8:1 (WCAG AA).
/// Used by the worker, onboarding and auth screens instead of `BC.inkFaint` for anything a person has to read or recognise.
const kInkMuted = Color(0xFF6B645F);

/// Wire values of the optional "why not?" reason when a worker hides a job (same as backend `worker_extras.HIDE_REASONS`).
const hideReasons = ['too_far', 'low_pay', 'not_my_work'];

enum FeedWhen { any, today, tomorrow, week }

/// Newest first is the default (and first in the sort sheet).
enum FeedSort { newest, best, nearest, pay }

/// The worker's job-feed chips: how far, urgent only, when, which trade, and the sort order.
/// The server sends every job near the worker with `distance_km`, `urgent`, `scheduled_for`/`start_date`, `est_pay_inr` and
/// `match_score` ("Best for you": nearness + urgency + fair pay + customer score); filtering and sorting happen here so the chips respond instantly
/// (also offline, on the cached list) and the choice is remembered between launches.
class FeedFilters {
  const FeedFilters({this.maxKm, this.urgentOnly = false, this.when = FeedWhen.any, this.trade, this.sort = FeedSort.newest});

  /// null = any distance; the chips offer 3 and 10.
  final double? maxKm;
  final bool urgentOnly;
  final FeedWhen when;

  /// null = all of the worker's trades.
  final String? trade;
  final FeedSort sort;

  /// v2: the default order became "Newest" (owner request "feed"); a v1 choice is read once, its chips kept and its
  /// order reset to Newest.
  static const prefsKey = 'feed_filters_v2';
  static const legacyPrefsKey = 'feed_filters_v1';
  static const distances = <double>[3, 10];

  /// True when at least one chip hides jobs (the sort order alone is not a filter).
  bool get active => maxKm != null || urgentOnly || when != FeedWhen.any || trade != null;

  FeedFilters withKm(double? v) => FeedFilters(maxKm: v, urgentOnly: urgentOnly, when: when, trade: trade, sort: sort);
  FeedFilters withUrgent(bool v) => FeedFilters(maxKm: maxKm, urgentOnly: v, when: when, trade: trade, sort: sort);
  FeedFilters withWhen(FeedWhen v) => FeedFilters(maxKm: maxKm, urgentOnly: urgentOnly, when: v, trade: trade, sort: sort);
  FeedFilters withTrade(String? v) => FeedFilters(maxKm: maxKm, urgentOnly: urgentOnly, when: when, trade: v, sort: sort);
  FeedFilters withSort(FeedSort v) => FeedFilters(maxKm: maxKm, urgentOnly: urgentOnly, when: when, trade: trade, sort: v);

  /// All filters off, the sort order kept.
  FeedFilters cleared() => FeedFilters(sort: sort);

  Json toJson() => {'km': maxKm, 'urgent': urgentOnly, 'when': when.name, 'trade': trade, 'sort': sort.name};

  static FeedFilters fromJson(Json j) => FeedFilters(
        maxKm: (j['km'] as num?)?.toDouble(),
        urgentOnly: j['urgent'] == true,
        when: FeedWhen.values.firstWhere((e) => e.name == j['when'], orElse: () => FeedWhen.any),
        trade: j['trade'] as String?,
        sort: FeedSort.values.firstWhere((e) => e.name == j['sort'], orElse: () => FeedSort.newest),
      );

  static Future<FeedFilters> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString(prefsKey);
      if (raw != null) return fromJson((jsonDecode(raw) as Map).cast<String, dynamic>());
      final old = p.getString(legacyPrefsKey);
      if (old == null) return const FeedFilters();
      return fromJson((jsonDecode(old) as Map).cast<String, dynamic>()).withSort(FeedSort.newest);
    } catch (_) {
      return const FeedFilters();
    }
  }

  Future<void> save() async {
    try {
      await (await SharedPreferences.getInstance()).setString(prefsKey, jsonEncode(toJson()));
    } catch (_) {/* remembering the choice is best effort */}
  }

  /// The day the work is wanted: the scheduled time when there is one, else the start date.
  static DateTime? jobDay(Json j) {
    final s = DateTime.tryParse('${j['scheduled_for'] ?? ''}')?.toLocal();
    if (s != null) return DateTime(s.year, s.month, s.day);
    final d = DateTime.tryParse('${j['start_date'] ?? ''}');
    return d == null ? null : DateTime(d.year, d.month, d.day);
  }

  bool matches(Json j, DateTime now) {
    if (maxKm != null) {
      final d = j['distance_km'] as num?;
      if (d != null && d > maxKm!) return false; // unknown distance (no location yet): cannot judge, keep it
    }
    if (urgentOnly && j['urgent'] != true) return false;
    if (trade != null && !((j['trades'] as List?) ?? const []).any((t) => (t as Map)['code'] == trade)) return false;
    if (when != FeedWhen.any) {
      final day = jobDay(j);
      if (day == null) return false;
      final today = DateTime(now.year, now.month, now.day);
      final diff = DateTime.utc(day.year, day.month, day.day).difference(DateTime.utc(today.year, today.month, today.day)).inDays;
      final ok = switch (when) {
        FeedWhen.today => diff <= 0, // work that was due earlier and is still open counts as "today"
        FeedWhen.tomorrow => diff == 1,
        FeedWhen.week => diff <= 6,
        FeedWhen.any => true,
      };
      if (!ok) return false;
    }
    return true;
  }

  /// Filters, then sorts. Urgent jobs stay on top for "Best for you" and "Newest".
  List<Json> apply(List<Json> jobs, {DateTime? now}) {
    final t = now ?? DateTime.now();
    final out = jobs.where((j) => matches(j, t)).toList();
    num score(Json j) => (j['match_score'] as num?) ?? 0;
    int newest(Json a, Json b) => '${b['posted_at']}'.compareTo('${a['posted_at']}');
    int urgentFirst(Json a, Json b) => (b['urgent'] == true ? 1 : 0) - (a['urgent'] == true ? 1 : 0);
    int byDist(Json a, Json b) {
      final x = (a['distance_km'] as num?)?.toDouble(), y = (b['distance_km'] as num?)?.toDouble();
      if (x == null && y == null) return 0;
      if (x == null) return 1;
      if (y == null) return -1;
      return x.compareTo(y);
    }

    int cmp(Json a, Json b) {
      switch (sort) {
        case FeedSort.best:
          final u = urgentFirst(a, b);
          if (u != 0) return u;
          final s = score(b).compareTo(score(a));
          return s != 0 ? s : newest(a, b);
        case FeedSort.nearest:
          final d = byDist(a, b);
          return d != 0 ? d : newest(a, b);
        case FeedSort.pay:
          final p = ((b['est_pay_inr'] as num?) ?? 0).compareTo((a['est_pay_inr'] as num?) ?? 0);
          return p != 0 ? p : newest(a, b);
        case FeedSort.newest:
          final u = urgentFirst(a, b);
          return u != 0 ? u : newest(a, b);
      }
    }

    // List.sort is not stable; the id tie-break keeps the order deterministic between rebuilds.
    out.sort((a, b) {
      final c = cmp(a, b);
      return c != 0 ? c : '${a['id']}'.compareTo('${b['id']}');
    });
    return out;
  }
}

/// `yyyy-MM-dd` week start -> the label under a bar ("3/11").
String weekLabel(String iso) {
  final d = DateTime.tryParse(iso);
  return d == null ? '' : '${d.day}/${d.month}';
}

/// Groups work-history rows by their `month` (yyyy-MM), newest month first, rows keep their order inside a month.
List<(String, List<Json>)> groupByMonth(List<Json> rows) {
  final order = <String>[];
  final m = <String, List<Json>>{};
  for (final r in rows) {
    final k = '${r['month'] ?? '${r['date']}'.substring(0, 7)}';
    if (!m.containsKey(k)) order.add(k);
    (m[k] ??= []).add(r);
  }
  order.sort((a, b) => b.compareTo(a));
  return [for (final k in order) (k, m[k]!)];
}

/// Bar height 0..1 for each week against the best week (a non-zero week never vanishes: minimum 4%).
List<double> barFractions(List<num> totals) {
  final top = totals.fold<num>(0, (a, b) => b > a ? b : a);
  return [for (final v in totals) top <= 0 ? 0.0 : (v <= 0 ? 0.0 : (v / top).clamp(0.04, 1.0).toDouble())];
}

/// "Best for you" score 0..100: nearness 40 + urgency 15 + fair pay 20 + customer 25.
/// Fair pay = how far the market median sits above the legal minimum wage. Mirror of backend `worker_extras.match_score`
/// (the demo backend computes it with this; the real server sends the same number as `match_score` on each feed card).
int matchScore({double? distanceKm, double radiusKm = 15, required bool urgent, num? estPayInr, num? minWageInr, Json? cust}) {
  final double near = distanceKm != null ? (40 * (1 - distanceKm / radiusKm).clamp(0.0, 1.0)).toDouble() : 20.0;
  final urg = urgent ? 15.0 : 0.0;
  var pay = 10.0;
  if (estPayInr != null && estPayInr > 0 && minWageInr != null && minWageInr > 0) {
    pay = (20 * ((estPayInr / minWageInr - 1) / 1.5).clamp(0.0, 1.0)).toDouble();
  }
  var c = 12.0;
  if (cust != null) {
    final r = cust['rating'] as num?;
    if (r != null) c = 25 * (r.toDouble() / 5);
    if (cust['pay'] == 'on_time') c = (c + 5).clamp(0.0, 25.0).toDouble();
    if (cust['risk'] != null) c = (c - 10).clamp(0.0, 25.0).toDouble();
  }
  return (near + urg + pay + c).clamp(0.0, 100.0).round();
}
