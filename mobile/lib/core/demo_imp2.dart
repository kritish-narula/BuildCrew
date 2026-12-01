part of 'demo_api.dart';

/// Demo twin of backend/app/domain/worker_extras.py + the /worker/{saved, jobs/{id}/hide|save, earnings/insights} routes.
/// Everything lives under `d['imp2']` (created lazily, so saved demo data from older versions keeps working):
///   marks: [{worker, job, kind: hidden|saved, reason?, at}]
extension _DemoImp2 on DemoApi {
  List<Json> _i2Marks(Json d) => ((d.putIfAbsent('imp2', () => <String, dynamic>{}) as Map).putIfAbsent('marks', () => <dynamic>[]) as List).cast<Json>();

  Set<String> _i2Set(Json d, String kind) =>
      {for (final m in _i2Marks(d).where((m) => m['worker'] == _me && m['kind'] == kind)) m['job'] as String};

  void _i2Drop(Json d, String jobId, String kind) => _i2Marks(d).removeWhere((m) => m['worker'] == _me && m['job'] == jobId && m['kind'] == kind);

  Future<void> _i2Hide(String jobId, String? reason) async {
    await _lag();
    if (reason != null && !hideReasons.contains(reason)) _err('err.validation');
    final d = await _d;
    final j = _row(d, 'jobs', jobId);
    if (j['direct_worker'] == _me) _err('err.validation'); // a "hire again" request is declined, not hidden
    final marks = _i2Marks(d);
    final cur = marks.where((m) => m['worker'] == _me && m['job'] == jobId && m['kind'] == 'hidden').firstOrNull;
    if (cur != null) {
      cur['reason'] = reason ?? cur['reason'];
    } else {
      marks.add({'worker': _me, 'job': jobId, 'kind': 'hidden', 'reason': reason, 'at': _now()});
    }
    _i2Drop(d, jobId, 'saved'); // not interested overrides a bookmark
    await _save();
  }

  Future<void> _i2Unhide(String jobId) async {
    await _lag();
    final d = await _d;
    _row(d, 'jobs', jobId);
    _i2Drop(d, jobId, 'hidden');
    await _save();
  }

  Future<void> _i2SaveJob(String jobId) async {
    await _lag();
    final d = await _d;
    _row(d, 'jobs', jobId);
    if (!_i2Set(d, 'saved').contains(jobId)) _i2Marks(d).add({'worker': _me, 'job': jobId, 'kind': 'saved', 'reason': null, 'at': _now()});
    _i2Drop(d, jobId, 'hidden'); // saving brings a hidden job back
    await _save();
  }

  Future<void> _i2Unsave(String jobId) async {
    await _lag();
    final d = await _d;
    _row(d, 'jobs', jobId);
    _i2Drop(d, jobId, 'saved');
    await _save();
  }

  Future<List<Json>> _i2Saved() async {
    final d = await _d;
    final ids = _i2Set(d, 'saved');
    if (ids.isEmpty) return [];
    return _feedRows(ids);
  }

  /// What the work should pay this worker (fair median, skill-ladder scaled) and its legal floor: feeds "Highest pay" + "Best for you".
  (num, num) _i2EstPay(Json d, Json me, Json j) {
    final mult = (_levelOf(me)['fair_multiplier'] as num).toDouble();
    final myTrades = me['trades'] as List;
    final items = (j['items'] as List).cast<Map>();
    if (j['kind'] == 'team') {
      final it = items.where((it) => myTrades.isEmpty || myTrades.contains(it['trade'])).firstOrNull ?? items.first;
      final days = (it['days'] as int?) ?? 1;
      final dw = DemoPricing.dayWageRange(it['trade'] as String, _cityOf(d, j));
      return ((dw['median'] as num) * mult * days, (dw['min_wage'] as num) * days);
    }
    final fr = DemoPricing.fairRange(_pricingItems(j), _cityOf(d, j), myTrades, mult);
    return (fr['median'] as num, fr['min_wage_total'] as num);
  }

  Future<Json> _i2Insights() async {
    await _lag();
    final d = await _d;
    DateTime day(DateTime t) => DateTime(t.year, t.month, t.day);
    DateTime weekStart(DateTime t) => DateTime(t.year, t.month, t.day - (t.weekday - 1));
    String iso(DateTime t) => '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
    final thisWs = weekStart(DateTime.now());
    final starts = [for (var i = 7; i >= 0; i--) DateTime(thisWs.year, thisWs.month, thisWs.day - 7 * i)];
    final weeks = {for (final s in starts) iso(s): 0.0};
    final byTrade = <String, double>{}, byLoc = <String, double>{};
    final days = <String>{};
    final history = <Json>[];
    final ratings = (d['ratings'] as List).cast<Map>();
    for (final a in _all(d, 'assignments').where((a) => a['worker_id'] == _me)) {
      final p = _paymentFor(d, a['id'] as String);
      if (p == null || (p['state'] != 'released' && p['state'] != 'split')) continue;
      final j = _row(d, 'jobs', a['job_id'] as String);
      final when = DateTime.tryParse('${p['released_at'] ?? a['completed_at'] ?? j['created_at']}')?.toLocal() ?? DateTime.now();
      final amt = (p['payout'] as num).toDouble();
      final trades = ({for (final it in j['items'] as List) (it as Map)['trade'] as String}.toList()..sort());
      final wk = iso(weekStart(when));
      if (weeks.containsKey(wk)) {
        weeks[wk] = weeks[wk]! + amt;
        days.add(iso(day(when)));
        if (trades.isNotEmpty) byTrade[trades.first] = (byTrade[trades.first] ?? 0) + amt;
        final loc = j['locality'] as String?;
        if (loc != null && loc.isNotEmpty) byLoc[loc] = (byLoc[loc] ?? 0) + amt;
      }
      final r = ratings.where((r) => r['assignment_id'] == a['id'] && r['direction'] == 'customer_to_worker' && r['is_auto'] != true).firstOrNull;
      final cust = _user(d, j['customer_id'] as String);
      history.add({'assignment_id': a['id'], 'job_id': j['id'], 'customer_name': ((cust['name'] as String?) ?? '').trim().split(' ').first,
        'date': iso(day(when)), 'month': iso(day(when)).substring(0, 7), 'amount_inr': amt,
        'rating': r == null ? null : double.parse((r['overall'] as num).toStringAsFixed(1)), 'locality': j['locality'], 'trades': trades});
    }
    for (final x in (d['attendance'] as List).cast<Map>()) {
      final a = _t(d, 'assignments')[x['assignment_id']] as Map?;
      if (a == null || a['worker_id'] != _me) continue;
      final t = DateTime.tryParse('${x['in']}')?.toLocal();
      if (t != null && weeks.containsKey(iso(weekStart(t)))) days.add(iso(day(t)));
    }
    history.sort((a, b) => (b['date'] as String).compareTo(a['date'] as String));
    final total8 = weeks.values.fold<double>(0, (s, v) => s + v);
    final keys = starts.map(iso).toList();
    final thisW = weeks[keys.last]!, lastW = weeks[keys[keys.length - 2]]!;
    MapEntry<String, double>? best(Map<String, double> m) =>
        m.isEmpty ? null : (m.entries.toList()..sort((a, b) => b.value != a.value ? b.value.compareTo(a.value) : b.key.compareTo(a.key))).first;
    final bt = best(byTrade), bl = best(byLoc);
    return {
      'weeks': [for (final k in keys) {'start': k, 'total_inr': weeks[k]}],
      'this_week_inr': thisW, 'last_week_inr': lastW,
      'change_pct': lastW > 0 ? ((thisW - lastW) / lastW * 100).round() : null,
      'days_worked': days.length, 'total_8w_inr': total8,
      'avg_per_day_inr': days.isEmpty ? 0 : (total8 / days.length).round(),
      'best_trade': bt == null ? null : {'code': bt.key, 'total_inr': bt.value},
      'best_locality': bl == null ? null : {'name': bl.key, 'total_inr': bl.value},
      'history': history,
    };
  }
}
