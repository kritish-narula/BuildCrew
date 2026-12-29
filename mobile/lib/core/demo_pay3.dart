part of 'demo_api.dart';

/// Demo twin of payment v3 (backend domain/balance.py + domain/bonus.py), single / homeowner jobs only:
///  * upfront: 25% advance (held for the worker) + visiting fee + platform fee + GST on both fees (+ Govt GST on work on the
///    FULL price) - math in MoneyRules.compute(advancePct: 25);
///  * the 75% balance is paid directly to the worker; the customer taps "I've paid" (UPI + optional 12-digit reference, or
///    cash) and the worker answers "Paisa mila" (advance released) / "Nahi mila" (balance dispute, advance stays held);
///  * customer said "paid", worker silent 48 h -> advance released anyway; work done, not paid after 24 h -> one reminder;
///  * 2+ open balance disputes block new job posts;
///  * visit bonus (v1.1.1): up to Rs 20 (= the visiting fee) x the customer's stars / 5 (5* Rs 20, 4* Rs 16, 3* Rs 12; unrated
///    after 48 h = the neutral auto-rating at MoneyRules.visitBonusAutoStars; customer cancels after he arrived = full Rs 20),
///    earned once the balance is confirmed (or that cancel), forfeited by a re-fix / lost dispute / no-show / worker
///    cancelling, paid monthly (1st, IST) once the rating is final. Bonus keys: amount, max (PAISE), stars, basis.
/// Payment row keys (rupees): scheme, advance, balance, visiting_fee + bal_marked_at, bal_method, bal_utr, bal_answer,
/// bal_answered_at, bal_reminded_at, bal_dispute_id, advance_outcome. Bonuses: d['money']['bonuses'] (amount in PAISE).
extension _DemoPay3 on DemoApi {
  bool _p3Adv(Json? p) => p != null && p['scheme'] == 'advance';

  /// v3 applies to single jobs; team escrow keeps the v2 "full" scheme. Re-fix visits have no payment.
  int? _p3Pct(Json job, Json a) =>
      job['kind'] != 'team' && a['item_id'] == null && ((a['kind'] as String?) ?? 'job') == 'job' ? MoneyRules.advancePct : null;

  String _p3First(Json d, String? uid) {
    if (uid == null) return 'BuildCrew';
    final n = ((_user(d, uid)['name'] as String?) ?? '').trim();
    return n.isEmpty ? 'BuildCrew' : n.split(' ').first;
  }

  // ------------------------------------------------------------------ visit bonus (mirror of bonus.py)
  List _p3Bonuses(Json d) => _mList(_mm(d), 'bonuses');

  Map? _p3BonusOf(Json d, String aid) => _p3Bonuses(d).cast<Map>().where((b) => b['assignment_id'] == aid).firstOrNull;

  void _p3BonusCreate(Json d, Json a, Json p) {
    if (!_p3Adv(p) || ((a['kind'] as String?) ?? 'job') != 'job' || _p3BonusOf(d, a['id'] as String) != null) return;
    final job = _row(d, 'jobs', a['job_id'] as String);
    final amount = min(MoneyRules.visitBonus(_mJobCity(d, job)), MoneyRules.paise((p['visiting_fee'] as num?) ?? 0));
    if (amount <= 0) return;
    _p3Bonuses(d).add(<String, dynamic>{'id': _id('vb'), 'assignment_id': a['id'], 'worker_id': a['worker_id'], 'amount': amount,
      'max': amount, 'stars': null, 'basis': null,
      'status': 'pending', 'reason': null, 'month': null, 'earned_at': null, 'created_at': _now(), 'payout_id': null});
  }

  int _p3BonusMax(Map b) => (b['max'] as int?) ?? (b['amount'] as int);

  /// The job's rating is final: amount = max x stars / 5 (mirror of bonus.set_stars). basis rating | auto.
  /// A real rating replaces an auto one while unpaid; cancel / legacy amounts never change.
  void _p3BonusStars(Json d, String aid, num? stars, String basis) {
    final b = _p3BonusOf(d, aid);
    if (b == null || b['status'] == 'paid' || b['basis'] == 'cancel' || b['basis'] == 'legacy' || (basis == 'auto' && b['basis'] == 'rating')) return;
    final st = (basis == 'auto' || stars == null) ? MoneyRules.visitBonusAutoStars : stars.toDouble();
    b['basis'] = (basis == 'auto' || stars == null) ? 'auto' : 'rating';
    b['stars'] = double.parse(st.toStringAsFixed(2));
    b['amount'] = MoneyRules.bonusByStars(_p3BonusMax(b), st);
  }

  /// Lazy (mirror of bonus.finalize): an unrated bonus takes the job's rating, or the auto stars after 48 h of silence.
  void _p3BonusFinalize(Json d, Map b, DateTime now) {
    if (b['basis'] != null || b['status'] == 'paid') return;
    final aid = b['assignment_id'] as String;
    final r = (d['ratings'] as List).cast<Map>().where((r) => r['assignment_id'] == aid && r['direction'] == 'customer_to_worker').firstOrNull;
    if (r != null) {
      _p3BonusStars(d, aid, r['is_auto'] == true ? null : r['overall'] as num, r['is_auto'] == true ? 'auto' : 'rating');
      return;
    }
    final a = _t(d, 'assignments')[aid] as Map?;
    final done = a == null ? null : _at(a['completed_at']);
    if (done != null && !now.isBefore(done.add(const Duration(hours: 48)))) _p3BonusStars(d, aid, null, 'auto');
  }

  void _p3BonusFinalizeAll(Json d, [DateTime? at]) {
    final now = at ?? DateTime.now();
    for (final b in _p3Bonuses(d).cast<Map>().where((b) => b['basis'] == null && (b['status'] == 'pending' || b['status'] == 'earned')).toList()) {
      _p3BonusFinalize(d, b, now);
    }
  }

  /// full: the customer cancelled after the worker arrived - nothing to rate, the full max.
  void _p3BonusEarn(Json d, String aid, {bool full = false}) {
    final b = _p3BonusOf(d, aid);
    if (b == null || b['status'] != 'pending') return;
    b['status'] = 'earned';
    b['earned_at'] = _now();
    b['month'] = MoneyRules.monthOf(DateTime.now());
    b['reason'] = null;
    if (full) {
      b['basis'] = 'cancel';
      b['stars'] = null;
      b['amount'] = _p3BonusMax(b);
    } else {
      _p3BonusFinalize(d, b, DateTime.now());
    }
  }

  void _p3BonusForfeit(Json d, String aid, String reason) {
    final b = _p3BonusOf(d, aid);
    if (b == null || !(b['status'] == 'pending' || b['status'] == 'earned')) return;
    b['status'] = 'forfeited';
    b['reason'] = reason;
  }

  void _p3BonusDropPending(Json d, String aid) => _p3Bonuses(d).removeWhere((b) => b is Map && b['assignment_id'] == aid && b['status'] == 'pending');

  List<Map> _p3DueBonuses(Json d, [DateTime? at]) {
    final cur = MoneyRules.monthOf(at ?? DateTime.now());
    return _p3Bonuses(d).cast<Map>()
        .where((b) => b['status'] == 'earned' && b['payout_id'] == null && b['basis'] != null && b['month'] is String &&
            (b['month'] as String).compareTo(cur) < 0)
        .toList();
  }

  /// Pays every earned bonus of an EARLIER IST month: one credit (+ UPI payout when possible) per worker. Idempotent.
  Json _p3RunMonthly(Json d, [DateTime? at]) {
    _p3BonusFinalizeAll(d, at);
    final rows = _p3DueBonuses(d, at);
    final byWorker = <String, List<Map>>{};
    for (final b in rows) {
      byWorker.putIfAbsent(b['worker_id'] as String, () => []).add(b);
    }
    var total = 0;
    byWorker.forEach((wid, items) {
      final amount = items.fold<int>(0, (s, b) => s + (b['amount'] as int));
      final months = {for (final b in items) b['month'] as String}.toList()..sort();
      final w = _user(d, wid);
      String? payoutId;
      if ((w['kyc'] as int? ?? 0) >= 1 && w['upi'] != null) {
        payoutId = _id('po');
        (d['payouts'] as List).add({'id': payoutId, 'worker_id': wid, 'amount': MoneyRules.inr(amount), 'upi': _maskUpi(w['upi'] as String),
          'at': _now(), 'source': 'bonus', 'state': 'processing', 'assignment_id': null, 'notified': true});
      }
      for (final b in items) {
        b['status'] = 'paid';
        b['payout_id'] = payoutId ?? 'credit';
      }
      w['earned'] = ((w['earned'] as num?) ?? 0) + MoneyRules.inr(amount);
      _notify(d, wid, 'visit_bonus_paid', title: 'Visit bonus ₹${MoneyRules.inr(amount)} paid',
          text: '₹${MoneyRules.inr(amount)} visit bonus for ${items.length} jobs (${months.last}) is added to your earnings.',
          titleHi: 'आने का बोनस ₹${MoneyRules.inr(amount)} मिला', textHi: '${items.length} कामों (${months.last}) का बोनस आपकी कमाई में जुड़ गया।');
      total += amount;
    });
    return {'workers': byWorker.length, 'jobs': rows.length, 'amount_inr': MoneyRules.inr(total), 'month': MoneyRules.monthOf(at ?? DateTime.now())};
  }

  /// Paid bonuses count as released earnings (rupees).
  num _p3BonusCredited(Json d, String wid) => MoneyRules.inr(_p3Bonuses(d).cast<Map>()
      .where((b) => b['worker_id'] == wid && b['status'] == 'paid')
      .fold<int>(0, (s, b) => s + (b['amount'] as int)));

  String _p3Iso(DateTime t) => '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  Json _p3BonusRow(Json d, Map b) {
    final a = _t(d, 'assignments')[b['assignment_id']] as Map?;
    final j = a == null ? null : _t(d, 'jobs')[a['job_id']] as Map?;
    return {'id': b['id'], 'job_id': j?['id'], 'locality': j?['locality'], 'customer_name': j == null ? null : _p3First(d, j['customer_id'] as String?),
      'amount_inr': MoneyRules.inr(b['amount'] as int), 'status': b['status'], 'reason': b['reason'], 'month': b['month'],
      'max_inr': MoneyRules.inr(_p3BonusMax(b)), 'stars': b['stars'], 'basis': b['basis'], 'rated': b['basis'] != null,
      'date': ((b['earned_at'] ?? b['created_at']) as String).substring(0, 10),
      'pay_on': b['status'] == 'earned' && b['month'] is String ? _p3Iso(MoneyRules.bonusPayDate(b['month'] as String)) : null};
  }

  Json _p3BonusView(Json d, String wid) {
    final cur = MoneyRules.monthOf(DateTime.now());
    final rows = _p3Bonuses(d).cast<Map>().where((b) => b['worker_id'] == wid).toList()
      ..sort((x, y) => (y['created_at'] as String).compareTo(x['created_at'] as String));
    for (final b in rows) {
      _p3BonusFinalize(d, b, DateTime.now()); // lazy: a rating given / 48 h passed fixes the amount
    }
    final earned = rows.where((b) => b['status'] == 'earned').toList();
    final pending = rows.where((b) => b['status'] == 'pending').toList();
    final month = earned.where((b) => b['month'] == cur && b['basis'] != null).toList();
    final awaiting = earned.where((b) => b['basis'] == null).toList();
    int sum(Iterable<Map> xs) => xs.fold<int>(0, (s, b) => s + (b['amount'] as int));
    final hist = <String, Json>{};
    for (final b in rows.where((b) => b['status'] == 'paid')) {
      final m = (b['month'] as String?) ?? cur;
      final h = hist.putIfAbsent(m, () => {'month': m, 'amount_inr': 0, 'jobs': 0, 'paid_on': _p3Iso(MoneyRules.bonusPayDate(m))});
      h['amount_inr'] = (h['amount_inr'] as num) + MoneyRules.inr(b['amount'] as int);
      h['jobs'] = (h['jobs'] as int) + 1;
    }
    return {'month': cur, 'pay_on': _p3Iso(MoneyRules.bonusPayDate(cur)), 'this_month_inr': MoneyRules.inr(sum(month)), 'this_month_jobs': month.length,
      'earned_unpaid_inr': MoneyRules.inr(sum(earned)), 'pending_inr': MoneyRules.inr(sum(pending)), 'pending_jobs': pending.length,
      'awaiting_rating_jobs': awaiting.length,
      'awaiting_rating_up_to_inr': MoneyRules.inr(awaiting.fold<int>(0, (s, b) => s + _p3BonusMax(b))),
      'max_per_job_inr': MoneyRules.inr(MoneyRules.visitBonus(null)), 'rating_based': true,
      'jobs': [for (final b in rows.take(30)) _p3BonusRow(d, b)],
      'payouts': (hist.values.toList()..sort((x, y) => (y['month'] as String).compareTo(x['month'] as String)))};
  }

  // ------------------------------------------------------------------ direct balance (mirror of balance.py)
  String? _p3State(Json? pp) {
    if (pp == null || !_p3Adv(pp)) return null;
    final Json p = pp;
    if (p['bal_answer'] == 'paid') return 'confirmed';
    if (p['advance_outcome'] == 'auto') return 'auto';
    if (p['advance_outcome'] == 'admin_release' || p['advance_outcome'] == 'admin_refund') return 'settled';
    if (p['bal_answer'] == 'not_paid') return 'not_paid';
    return p['bal_marked_at'] != null ? 'marked' : 'due';
  }

  bool _p3DisputeOpen(Json d, Json p) => ((d['disputes'] as List?) ?? const [])
      .cast<Map>()
      .any((x) => x['id'] == p['bal_dispute_id'] && x['status'] != 'resolved');

  Json? _p3BalanceView(Json d, Json a, Json? pp, String viewer) {
    if (pp == null || !_p3Adv(pp)) return null;
    final Json p = pp;
    final j = _row(d, 'jobs', a['job_id'] as String);
    final marked = _at(p['bal_marked_at']);
    final out = <String, dynamic>{
      'state': _p3State(p), 'amount_inr': p['balance'], 'advance_inr': p['advance'], 'price_inr': p['labour'], 'advance_pct': MoneyRules.advancePct,
      'due': j['status'] == 'completed' && a['released_at'] == null, 'marked_at': p['bal_marked_at'], 'method': p['bal_method'], 'utr': p['bal_utr'],
      'answer': p['bal_answer'], 'answered_at': p['bal_answered_at'], 'advance_state': p['state'], 'advance_outcome': p['advance_outcome'],
      'auto_release_at': marked != null && p['bal_answer'] == null && p['state'] == 'held'
          ? marked.add(const Duration(hours: MoneyRules.balanceAutoReleaseHours)).toIso8601String()
          : null,
      'auto_release_hours': MoneyRules.balanceAutoReleaseHours, 'dispute_open': _p3DisputeOpen(d, p),
    };
    if (viewer == 'customer') {
      final w = _user(d, a['worker_id'] as String);
      final upi = w['upi'] as String?;
      out['worker_name'] = w['name'];
      out['worker_upi'] = MoneyRules.validVpa(upi) && a['released_at'] == null ? upi : null;
      out['job_ref'] = 'BC${(a['job_id'] as String).replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase()}';
    } else if (viewer == 'worker') {
      out['customer_name'] = _p3First(d, j['customer_id'] as String?);
      final b = _p3BonusOf(d, a['id'] as String);
      out['visit_bonus'] = b == null
          ? null
          : {'amount_inr': MoneyRules.inr(b['amount'] as int), 'status': b['status'], 'reason': b['reason'],
              'max_inr': MoneyRules.inr(_p3BonusMax(b)), 'stars': b['stars'], 'basis': b['basis'], 'rated': b['basis'] != null,
              'pay_on': b['month'] is String ? _p3Iso(MoneyRules.bonusPayDate(b['month'] as String)) : null};
    }
    return out;
  }

  /// Held advance -> the worker (same path as an escrow release: earnings + same-day UPI payout). Earns the visit bonus.
  void _p3ReleaseAdvance(Json d, Json a, Json p, String outcome) {
    if (p['state'] == 'held') {
      p['state'] = 'released';
      p['released_at'] = _now();
      p['advance_outcome'] = outcome;
      final w = _user(d, a['worker_id'] as String);
      w['earned'] = ((w['earned'] as num?) ?? 0) + (p['payout'] as num);
      _autoPayout(d, a, p['payout'] as num);
      _f2OnJobDone(d, a);
      _notify(d, a['worker_id'] as String?, 'payment_released', jobId: a['job_id'] as String?, assignmentId: a['id'] as String?);
    }
    _p3BonusEarn(d, a['id'] as String);
  }

  /// Refund (100 - share)% of the held advance and of the Govt GST on work; BuildCrew keeps its fees. State -> split.
  num _p3RefundAdvance(Json d, Json a, Json p, {int sharePct = 0}) {
    if (p['state'] != 'held') _err('err.payment_not_held');
    final share = sharePct < 0 ? 0 : (sharePct > 99 ? 99 : sharePct);
    final adv = MoneyRules.paise((p['advance'] as num?) ?? 0);
    final lab = MoneyRules.paise((p['labour_gst'] as num?) ?? 0);
    final workerPart = adv * share ~/ 100, labKeep = lab * share ~/ 100;
    final kept = MoneyRules.paise((p['fee'] as num?) ?? 0) + MoneyRules.paise((p['visiting_fee'] as num?) ?? 0) +
        MoneyRules.paise((p['fee_gst'] as num?) ?? 0) + MoneyRules.paise((p['urgent_fee'] as num?) ?? 0) + MoneyRules.paise((p['card'] as num?) ?? 0);
    final refund = max(0, min(MoneyRules.paise(p['amount'] as num) - kept, (adv - workerPart) + (lab - labKeep)));
    p['refund'] = MoneyRules.inr(refund);
    p['payout'] = MoneyRules.inr(workerPart);
    p['labour_gst'] = MoneyRules.inr(labKeep);
    p['state'] = 'split';
    p['released_at'] = _now();
    if (workerPart > 0) {
      final w = _user(d, a['worker_id'] as String);
      w['earned'] = ((w['earned'] as num?) ?? 0) + MoneyRules.inr(workerPart);
      _autoPayout(d, a, MoneyRules.inr(workerPart));
    }
    if (refund > 0) {
      _notify(d, _row(d, 'jobs', a['job_id'] as String)['customer_id'] as String?, 'refund_done', jobId: a['job_id'] as String?,
          assignmentId: a['id'] as String?);
    }
    return MoneyRules.inr(refund);
  }

  /// 48 h auto-release after "paid" + the 24 h reminder. True when something changed.
  bool _p3Tick(Json d, Json a, DateTime now) {
    final pp = _paymentFor(d, a['id'] as String);
    if (pp == null || !_p3Adv(pp) || a['released_at'] != null) return false;
    final Json p = pp;
    final j = _row(d, 'jobs', a['job_id'] as String);
    if (j['status'] != 'completed') return false;
    final marked = _at(p['bal_marked_at']);
    if (p['state'] == 'held' && marked != null && p['bal_answer'] == null &&
        !now.isBefore(marked.add(const Duration(hours: MoneyRules.balanceAutoReleaseHours)))) {
      _p3ReleaseAdvance(d, a, p, 'auto');
      return true;
    }
    final done = _at(a['completed_at']);
    if (marked == null && p['bal_answer'] == null && p['bal_reminded_at'] == null && done != null &&
        !now.isBefore(done.add(const Duration(hours: MoneyRules.balanceReminderHours)))) {
      p['bal_reminded_at'] = _now();
      final name = _p3First(d, a['worker_id'] as String?);
      _notify(d, j['customer_id'] as String?, 'balance_reminder', jobId: j['id'] as String?, assignmentId: a['id'] as String?,
          withUser: a['worker_id'] as String?, title: 'Pay ₹${p['balance']} to $name',
          text: 'The work is done. Pay ₹${p['balance']} directly to $name by UPI or cash, then tap I\'ve paid.',
          titleHi: '$name को ₹${p['balance']} दें', textHi: 'काम पूरा हुआ। सीधे UPI या नकद दें, फिर "मैंने दे दिए" दबाएँ।');
      return true;
    }
    return false;
  }

  void _p3Sweep(Json d) {
    final now = DateTime.now();
    for (final a in _all(d, 'assignments').toList()) {
      _p3Tick(d, a, now);
    }
    _p3BonusFinalizeAll(d, now); // v1.1.1: unrated jobs silent 48 h -> bonus at the auto-rating stars
    if (_p3DueBonuses(d).isNotEmpty) _p3RunMonthly(d);
  }

  int _p3OpenUnpaid(Json d, String cid) => ((d['disputes'] as List?) ?? const []).cast<Map>().where((x) {
        if (x['kind'] != 'balance_unpaid' || x['status'] == 'resolved') return false;
        final a = _t(d, 'assignments')[x['assignment_id']] as Map?;
        return a != null && (_t(d, 'jobs')[a['job_id']] as Map?)?['customer_id'] == cid;
      }).length;

  (int, int) _p3PayFacts(Json d, String cid) {
    var paid = 0, notPaid = 0;
    for (final p in _all(d, 'payments').where((p) => p['bal_answer'] != null)) {
      final a = _t(d, 'assignments')[p['assignment_id']] as Map?;
      if (a == null || (_t(d, 'jobs')[a['job_id']] as Map?)?['customer_id'] != cid) continue;
      if (p['bal_answer'] == 'paid') paid++;
      if (p['bal_answer'] == 'not_paid') notPaid++;
    }
    return (paid, notPaid);
  }

  /// "You pay Rs X now, Rs Y to the worker after the work" for a pending quote (UPI, offer preview, no referral).
  Json? _p3Split(Json d, Json job, Json bid) {
    if (job['kind'] == 'team') return null;
    final cust = _user(d, job['customer_id'] as String);
    final trades = [for (final it in job['items'] as List) (it as Map)['trade'] as String];
    final labGst = MoneyRules.labourGstBp(trades, workerHasGstin: validGstin(_mWorkerGstin(d, bid['worker_id'] as String)));
    final base = MoneyRules.baseFee(1, _mJobCity(d, job));
    final (code, offer) = _mBestOffer(d, cust, job, base);
    final f = MoneyRules.compute(MoneyRules.paise(bid['price'] as num), city: _mJobCity(d, job), labourGstBp: labGst, offerPaise: offer,
        offerCode: code, urgentFeePaise: _urgentLive(job) ? DemoApi.urgentFee * 100 : 0, advancePct: MoneyRules.advancePct);
    return {'now_inr': MoneyRules.inr(f.totalPaise), 'later_inr': MoneyRules.inr(f.balancePaise), 'advance_inr': MoneyRules.inr(f.advancePaise),
      'price_inr': bid['price'], 'advance_pct': MoneyRules.advancePct};
  }

  Json _p3Check(Json d, Json a) {
    final pp = _paymentFor(d, a['id'] as String);
    if (pp == null || !_p3Adv(pp) || ((a['kind'] as String?) ?? 'job') != 'job' || a['released_at'] != null) _err('err.validation');
    final Json p = pp;
    if (_row(d, 'jobs', a['job_id'] as String)['status'] != 'completed' || p['state'] == 'created') _err('err.balance_not_due');
    return p;
  }

  /// Customer cancels AFTER the worker arrived (start code verified), before he finished: advance (+ Govt GST on work)
  /// back, BuildCrew keeps the visiting + platform fee (+ GST), the worker's visit bonus is earned. Job cancelled.
  Json _p3CancelAfterArrival(Json d, Json j, Json a) {
    final pp = _paymentFor(d, a['id'] as String);
    if (pp == null || !_p3Adv(pp) || pp['state'] != 'held' || j['status'] != 'in_progress' || a['started_at'] == null || a['worker_done_at'] != null) {
      _err('err.job_started_dispute');
    }
    final Json p = pp;
    final refunded = _p3RefundAdvance(d, a, p);
    p['advance_outcome'] = 'refund';
    _f2FreeCredit(d, a);
    a['released_at'] = _now();
    a['release_reason'] = 'cancelled_after_arrival';
    _row(d, 'bids', a['bid_id'] as String)['status'] = 'withdrawn';
    _event(a, 'released', 'customer', reasons: ['cancelled_after_arrival']);
    j['status'] = 'cancelled';
    _p3BonusEarn(d, a['id'] as String, full: true); // he travelled, nothing to rate: the full max bonus
    _notify(d, a['worker_id'] as String?, 'visit_cancelled', jobId: j['id'] as String?, assignmentId: a['id'] as String?,
        title: 'Customer cancelled after you came', text: 'You still get the visit bonus at month end.',
        titleHi: 'आपके आने के बाद ग्राहक ने काम रद्द किया', textHi: 'महीने के अंत में आने का बोनस फिर भी मिलेगा।');
    return {'status': 'cancelled', 'refunded_inr': refunded, 'kept_inr': MoneyRules.inr(MoneyRules.paise(p['amount'] as num) - MoneyRules.paise(refunded))};
  }

  // ------------------------------------------------------------------ API
  Future<Json> _p3MarkPaid(String jobId, String method, String? utr) async {
    await _lag();
    final d = await _d;
    final j = _own(d, jobId);
    final a = _assignmentFor(d, j['id'] as String) ?? _err('err.not_found');
    final p = _p3Check(d, a);
    if (method != 'upi' && method != 'cash') _err('err.validation');
    var ref = (utr ?? '').replaceAll(' ', '').trim();
    if (method == 'cash') ref = '';
    if (ref.isNotEmpty && !MoneyRules.validUtr(ref)) _err('err.utr_invalid');
    final first = p['bal_marked_at'] == null;
    p['bal_method'] = method;
    p['bal_utr'] = ref.isEmpty ? null : ref;
    p['bal_marked_at'] ??= _now();
    if (first && p['bal_answer'] == null) {
      final name = _p3First(d, _me);
      _notify(d, a['worker_id'] as String?, 'balance_marked', jobId: jobId, assignmentId: a['id'] as String?, withUser: _me,
          title: '$name says ₹${p['balance']} is paid', text: 'Did you get ₹${p['balance']}? Tap Paisa mila or Nahi mila.',
          titleHi: '$name कह रहे हैं ₹${p['balance']} दे दिए', textHi: 'क्या आपको ₹${p['balance']} मिले? "पैसा मिला" या "नहीं मिला" दबाएँ।');
    }
    await _save();
    return _p3BalanceView(d, a, p, 'customer')!;
  }

  Future<Json> _p3WorkerAnswer(String assignmentId, bool paid) async {
    await _lag();
    final d = await _d;
    final a = _row(d, 'assignments', assignmentId);
    if (a['worker_id'] != _me) _err('err.forbidden');
    final p = _p3Check(d, a);
    final j = _row(d, 'jobs', a['job_id'] as String);
    final disputes = (d['disputes'] ??= <dynamic>[]) as List;
    if (paid) {
      p['bal_answer'] = 'paid';
      p['bal_answered_at'] = _now();
      for (final x in disputes.cast<Map>().where((x) => x['id'] == p['bal_dispute_id'] && x['status'] != 'resolved')) {
        x['status'] = 'resolved';
        x['resolution'] = 'worker confirmed the balance was paid';
      }
      _p3ReleaseAdvance(d, a, p, 'confirmed');
    } else if (p['bal_answer'] != 'not_paid' || p['bal_dispute_id'] == null) {
      if (p['bal_answer'] == 'paid') _err('err.validation');
      p['bal_answer'] = 'not_paid';
      p['bal_answered_at'] = _now();
      final id = _id('d');
      disputes.add(<String, dynamic>{'id': id, 'assignment_id': assignmentId, 'kind': 'balance_unpaid', 'by': 'worker', 'status': 'open',
        'created_at': _now(), 'reason': 'Balance Rs ${p['balance']} not received (paid directly, outside BuildCrew).'});
      p['bal_dispute_id'] = id;
      final name = _p3First(d, _me);
      _notify(d, j['customer_id'] as String?, 'balance_unpaid', jobId: j['id'] as String?, assignmentId: assignmentId, withUser: _me,
          title: 'Worker says ₹${p['balance']} not received', text: '$name says the ₹${p['balance']} balance was not paid. Please pay $name directly today.',
          titleHi: 'मज़दूर कह रहा है ₹${p['balance']} नहीं मिले', textHi: '$name कह रहे हैं ₹${p['balance']} बाकी नहीं मिले। कृपया आज ही सीधे दें।');
    }
    await _save();
    return _p3BalanceView(d, a, p, 'worker')!;
  }

  /// Demo "support team" (Profile -> demo tools / [DemoApi.demoSkipTime]): decides an open balance dispute for the worker.
  void _p3DemoResolve(Json d, Json a) {
    final pp = _paymentFor(d, a['id'] as String);
    if (pp == null || !_p3Adv(pp)) return;
    final Json p = pp;
    for (final x in ((d['disputes'] as List?) ?? const []).cast<Map>().where((x) => x['id'] == p['bal_dispute_id'] && x['status'] != 'resolved')) {
      x['status'] = 'resolved';
      x['resolution'] = 'advance released to worker';
      _p3ReleaseAdvance(d, a, p, 'admin_release');
    }
  }

  Future<Json> _p3SetUpi(String upi) async {
    await _lag();
    final v = upi.trim();
    if (v.isNotEmpty && !MoneyRules.validVpa(v)) _err('err.upi_vpa_invalid');
    final d = await _d;
    final u = _user(d);
    u['upi'] = v.isEmpty ? null : v.toLowerCase();
    await _save();
    return {'ok': true, 'upi_id': u['upi'], 'upi': _maskUpi(u['upi'] as String?)};
  }
}
