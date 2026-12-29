part of 'demo_api.dart';

/// Demo twin of the money-v2 backend (domain/fees.py, offers.py, wallet.py, cash.py, cities.py). Pure math lives in
/// money.dart (MoneyRules, PAISE ints); this file applies it to the demo tables. Payment rows keep RUPEES (num) like the
/// rest of DemoApi. New state lives under `d['money']` (created lazily, so older saved demo data keeps working):
///   wallets: {userId: balancePaise}     txns: [{id, user, kind, amount_paise, fee_paise, gst_paise, offer_code, offer_paise,
///   job_id, assignment_id, day, at}]    confirms: [{assignment_id, day, status, amount_inr, complaint_id}]
///   complaints: [{id, assignment_id, customer_id, worker_id, day, status, reason, at}]   gstin: {workerId: gstin}
extension _DemoMoney on DemoApi {
  static const _live = ['created', 'held', 'released', 'split'];
  static const _paid = ['held', 'released', 'split'];

  Json _mm(Json d) => (d.putIfAbsent('money', () => <String, dynamic>{}) as Map).cast<String, dynamic>();
  Json _mMap(Json parent, String key) => (parent.putIfAbsent(key, () => <String, dynamic>{}) as Map).cast<String, dynamic>();
  List _mList(Json parent, String key) => parent.putIfAbsent(key, () => <dynamic>[]) as List;

  String? _mJobCity(Json d, Json j) {
    final c = (j['city'] as String?) ?? '';
    return c.isNotEmpty ? c : d['city'] as String?;
  }

  bool _mIsCash(Json j) => j['kind'] == 'team' && j['wage_mode'] == 'cash';

  String _mDay(DateTime t) => '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  // ------------------------------------------------------------------ offers (mirror of offers.py)
  /// Payments of these customers' jobs: (payment, job).
  List<(Json, Json)> _mPays(Json d, Set<String> customers, {List<String> states = _live, String? exclude}) {
    final out = <(Json, Json)>[];
    for (final p in _all(d, 'payments')) {
      if (p['id'] == exclude || !states.contains(p['state'])) continue;
      final a = _t(d, 'assignments')[p['assignment_id']] as Map?;
      if (a == null) continue;
      final j = _t(d, 'jobs')[a['job_id']] as Map?;
      if (j == null || !customers.contains(j['customer_id'])) continue;
      out.add((p, j.cast<String, dynamic>()));
    }
    return out;
  }

  Set<String> _mPeers(Json d, Json u) {
    final dev = u['device'] as String?;
    if (dev == null || dev.isEmpty) return {};
    return {for (final x in _all(d, 'users')) if (x['device'] == dev && x['id'] != u['id']) x['id'] as String};
  }

  int _mOfferPaise(Json p) => MoneyRules.paise((p['offer'] as num?) ?? 0);

  bool _mHasWalletHire(Json d, Set<String> users, {String? notJob}) => _mList(_mm(d), 'txns')
      .cast<Map>()
      .any((t) => users.contains(t['user']) && t['kind'] == 'hire_fee' && (notJob == null || t['job_id'] != notJob));

  int _mFirstLeft(Json d, Json cust, Json job, {String? exclude}) {
    final mine = _mPays(d, {cust['id'] as String}, exclude: exclude);
    if (mine.any((x) => x.$2['id'] != job['id'])) return 0;
    if (_mHasWalletHire(d, {cust['id'] as String}, notJob: job['id'] as String)) return 0;
    final peers = _mPeers(d, cust);
    if (peers.isNotEmpty && _mPays(d, peers).any((x) => x.$1['offer_code'] == 'first_booking')) return 0;
    final used = mine.where((x) => x.$2['id'] == job['id']).fold<int>(0, (s, x) => s + _mOfferPaise(x.$1));
    return max(0, MoneyRules.firstBookingCapPaise - used);
  }

  int _mSecondLeft(Json d, Json cust, Json job, {String? exclude}) {
    final paid = _mPays(d, {cust['id'] as String}, states: _paid, exclude: exclude);
    final others = {for (final x in paid) if (x.$2['id'] != job['id']) x.$2['id']};
    if (others.length != 1) return 0;
    DateTime? first;
    for (final x in paid.where((x) => x.$2['id'] != job['id'])) {
      final t = DateTime.tryParse('${x.$1['paid_at'] ?? x.$1['created_at'] ?? ''}');
      if (t != null && (first == null || t.isBefore(first))) first = t;
    }
    if (first == null || DateTime.now().isAfter(first.add(const Duration(days: MoneyRules.secondBookingDays)))) return 0;
    final live = _mPays(d, {cust['id'] as String}, exclude: exclude);
    if (live.any((x) => x.$1['offer_code'] == 'second_booking' && x.$2['id'] != job['id'])) return 0;
    final peers = _mPeers(d, cust);
    if (peers.isNotEmpty && _mPays(d, peers).any((x) => x.$1['offer_code'] == 'second_booking')) return 0;
    final used = live.where((x) => x.$2['id'] == job['id'] && x.$1['offer_code'] == 'second_booking').fold<int>(0, (s, x) => s + _mOfferPaise(x.$1));
    return max(0, MoneyRules.secondBookingPaise - used);
  }

  DateTime? _mTrialStart(Json d, Json cust) {
    final ids = {cust['id'] as String, ..._mPeers(d, cust)};
    DateTime? start;
    void see(Object? v) {
      final t = DateTime.tryParse('${v ?? ''}');
      if (t != null && (start == null || t.isBefore(start!))) start = t;
    }
    for (final x in _mPays(d, ids, states: const ['created', 'held', 'released', 'split', 'refunded'])) {
      if (x.$2['kind'] == 'team') see(x.$1['created_at']);
    }
    for (final t in _mList(_mm(d), 'txns').cast<Map>().where((t) => ids.contains(t['user']) && t['kind'] == 'hire_fee')) {
      see(t['at']);
    }
    return start;
  }

  DateTime? _mTrialUntil(Json d, Json cust) => _mTrialStart(d, cust)?.add(const Duration(days: MoneyRules.contractorTrialDays));

  bool _mTrial(Json d, Json cust, Json job) {
    if (job['kind'] != 'team' || cust['ctype'] != 'contractor') return false;
    final until = _mTrialUntil(d, cust);
    return until == null || DateTime.now().isBefore(until);
  }

  (String?, int) _mBestOffer(Json d, Json cust, Json job, int basePaise, {String? exclude}) => MoneyRules.bestOffer(basePaise,
      trial: _mTrial(d, cust, job), firstLeftPaise: _mFirstLeft(d, cust, job, exclude: exclude), secondLeftPaise: _mSecondLeft(d, cust, job, exclude: exclude));

  // ------------------------------------------------------------------ pricing one hire (mirror of flows.new_payment / reprice)
  String? _mWorkerGstin(Json d, String workerId) => _mMap(_mm(d), 'gstin')[workerId] as String?;

  (int, int, int) _mTerms(Json d, Json a, Json bid) {
    // (labour paise, days, Govt GST on work rate in bp - 0 = none)
    final job = _row(d, 'jobs', a['job_id'] as String);
    final price = MoneyRules.paise(bid['price'] as num);
    final hasGstin = validGstin(_mWorkerGstin(d, a['worker_id'] as String));
    if (a['item_id'] != null) {
      final it = (job['items'] as List).cast<Map>().firstWhere((x) => x['id'] == a['item_id']);
      final days = max(1, (a['days'] as int?) ?? 1);
      return (price * days, days, MoneyRules.labourGstBp([it['trade'] as String], workerHasGstin: hasGstin));
    }
    final trades = [for (final it in job['items'] as List) (it as Map)['trade'] as String];
    return (price, 1, MoneyRules.labourGstBp(trades, workerHasGstin: hasGstin));
  }

  /// The escrow order for one hire. Launch offer vs referral credit: whichever is larger (never both).
  Json _mNewPayment(Json d, Json job, Json a, Json bid, {int urgentPaise = 0, bool withReferral = true, bool paid = false}) {
    final cust = _user(d, job['customer_id'] as String);
    final (labour, days, labGst) = _mTerms(d, a, bid);
    final base = MoneyRules.baseFee(days, _mJobCity(d, job));
    var (code, offer) = _mBestOffer(d, cust, job, base);
    final pct = _p3Pct(job, a); // v3: single jobs pay 25% + fees upfront; team escrow keeps the full price
    final held = pct == null ? labour : MoneyRules.advanceOf(labour, pct);
    Map? credit;
    var referral = 0;
    if (withReferral) {
      final cs = _f2FreeCredits(d, cust['id'] as String);
      if (cs.isNotEmpty) {
        final r = min(MoneyRules.paise(cs.first['amount'] as num), held);
        if (MoneyRules.useReferral(r, offer)) {
          credit = cs.first;
          referral = r;
          code = null;
          offer = 0;
        }
      }
    }
    final f = MoneyRules.compute(labour, days: days, city: _mJobCity(d, job), labourGstBp: labGst, urgentFeePaise: urgentPaise,
        offerPaise: offer, offerCode: code, referralPaise: referral, advancePct: pct);
    final pid = _id('p');
    final row = <String, dynamic>{'id': pid, 'assignment_id': a['id'], ...f.toDemoRow(), 'state': paid ? 'held' : 'created', 'created_at': _now(),
      if (paid) 'method': 'upi', if (paid) 'paid_at': _now()};
    _t(d, 'payments')[pid] = row;
    if (paid) _p3BonusCreate(d, a, row);
    if (credit != null) credit['payment_id'] = pid;
    return row;
  }

  /// Before paying: the method (card adds "Payment charges") and launch offers are re-checked. A reserved referral stays.
  void _mReprice(Json d, Json a, Json p, String method) {
    if (p['state'] != 'created') return;
    final job = _row(d, 'jobs', a['job_id'] as String);
    final cust = _user(d, job['customer_id'] as String);
    final bid = _row(d, 'bids', a['bid_id'] as String);
    final (labour, days, labGst) = _mTerms(d, a, bid);
    final base = MoneyRules.baseFee(days, _mJobCity(d, job));
    final referral = MoneyRules.paise((p['discount'] as num?) ?? 0);
    final (String?, int) o = referral > 0 ? (null, 0) : _mBestOffer(d, cust, job, base, exclude: p['id'] as String);
    final f = MoneyRules.compute(labour, days: days, city: _mJobCity(d, job), labourGstBp: labGst,
        urgentFeePaise: MoneyRules.paise((p['urgent_fee'] as num?) ?? 0), offerPaise: o.$2, offerCode: o.$1, referralPaise: referral,
        method: method == 'card' ? 'card' : 'upi', advancePct: _p3Pct(job, a),
        visitingFeePaise: _p3Adv(p) ? MoneyRules.paise((p['visiting_fee'] as num?) ?? 0) : null);
    p.addAll(f.toDemoRow());
    p['method'] = method;
  }

  /// Payment view keys added by money v2 (rupees).
  Json _mPaymentExtra(Json p) {
    final amount = MoneyRules.paise(p['amount'] as num), card = MoneyRules.paise((p['card'] as num?) ?? 0);
    return {
      'labour_inr': p['labour'] ?? p['payout'], 'days': p['days'] ?? 1, 'base_fee_inr': p['base_fee'] ?? p['fee'], 'offer_code': p['offer_code'],
      'offer_discount_inr': p['offer'] ?? 0, 'fee_gst_inr': p['fee_gst'] ?? 0, 'labour_gst_inr': p['labour_gst'] ?? 0, 'card_charge_inr': p['card'] ?? 0,
      'labour_gst_pct': ((p['labour_gst'] as num?) ?? 0) > 0 ? ((p['labour_gst_bp'] as num?) ?? MoneyRules.labourGstDefaultBp) / 100 : 0,
      'upi_total_inr': MoneyRules.inr(amount - card), 'card_charge_if_card_inr': MoneyRules.inr(MoneyRules.cardCharge(amount - card)),
      'card_charge_pct': MoneyRules.cardChargePct, 'gst_rate_pct': MoneyRules.gstRatePct,
      // payment v3: platform_fee_inr = platform fee after offer + visiting fee (BuildCrew's fees, GST excluded), like the server
      'scheme': p['scheme'] ?? 'full', 'advance_inr': p['advance'] ?? 0, 'balance_inr': p['balance'] ?? 0, 'visiting_fee_inr': p['visiting_fee'] ?? 0,
      'platform_fee_only_inr': p['fee'] ?? 0,
      'platform_fee_inr': MoneyRules.inr(MoneyRules.paise((p['fee'] as num?) ?? 0) + MoneyRules.paise((p['visiting_fee'] as num?) ?? 0)),
      'advance_pct': p['scheme'] == 'advance' ? MoneyRules.advancePct : null, 'advance_outcome': p['advance_outcome'],
    };
  }

  // ------------------------------------------------------------------ fee wallet (mirror of wallet.py)
  int _mBalance(Json d, String uid) => (_mMap(_mm(d), 'wallets')[uid] as num?)?.toInt() ?? 0;

  Json _mDebit(Json d, String uid, String kind, int feePaise,
      {required String jobId, String? assignmentId, String? day, String? offerCode, int offerPaise = 0, bool allowNegative = false}) {
    final txns = _mList(_mm(d), 'txns');
    if (assignmentId != null) {
      final dup = txns.cast<Map>().where((t) => t['assignment_id'] == assignmentId && t['kind'] == kind && t['day'] == day).firstOrNull;
      if (dup != null) return dup.cast<String, dynamic>();
    }
    final fee = max(0, feePaise), gst = MoneyRules.pctOf(max(0, feePaise), MoneyRules.gstRatePct);
    final bal = _mBalance(d, uid);
    if (fee + gst > bal && !allowNegative) _err('err.wallet_low');
    _mMap(_mm(d), 'wallets')[uid] = bal - fee - gst;
    final t = <String, dynamic>{'id': _id('t'), 'user': uid, 'kind': kind, 'amount_paise': -(fee + gst), 'fee_paise': fee, 'gst_paise': gst,
      'offer_code': offerCode, 'offer_paise': offerPaise, 'job_id': jobId, 'assignment_id': assignmentId, 'day': day, 'at': _now()};
    txns.add(t);
    return t;
  }

  Json _mWalletView(Json d, String uid) {
    final rows = _mList(_mm(d), 'txns').cast<Map>().where((t) => t['user'] == uid).toList()
      ..sort((a, b) => (b['at'] as String).compareTo(a['at'] as String));
    return {
      'balance_inr': MoneyRules.inr(_mBalance(d, uid)), 'chips_inr': MoneyRules.walletChipsInr, 'min_inr': MoneyRules.walletMinInr,
      'max_inr': MoneyRules.walletMaxInr, 'gst_rate_pct': MoneyRules.gstRatePct,
      'fees_paid_inr': MoneyRules.inr(rows.where((t) => t['kind'] != 'topup').fold<int>(0, (s, t) => s - (t['amount_paise'] as int))),
      'items': [
        for (final t in rows.take(100))
          {'id': t['id'], 'kind': t['kind'], 'amount_inr': MoneyRules.inr(t['amount_paise'] as int), 'fee_inr': MoneyRules.inr(t['fee_paise'] as int),
            'gst_inr': MoneyRules.inr(t['gst_paise'] as int), 'offer_code': t['offer_code'], 'offer_inr': MoneyRules.inr((t['offer_paise'] as int?) ?? 0),
            'job_id': t['job_id'], 'assignment_id': t['assignment_id'], 'day': t['day'], 'status': 'done', 'at': t['at']}
      ],
    };
  }

  // ------------------------------------------------------------------ cash sites (mirror of cash.py)
  Set<String> _mWorked(Json d, Json a) => {for (final t in _checkins(d, a)) _mDay(t)};

  int _mOpenUnpaid(Json d, String customerId) =>
      _mList(_mm(d), 'complaints').cast<Map>().where((c) => c['customer_id'] == customerId && c['status'] != 'resolved').length;

  (String?, int, int) _mHireQuote(Json d, Json cust, Json job) {
    final base = MoneyRules.hireFee(_mJobCity(d, job));
    final trial = _mTrial(d, cust, job);
    return (trial ? 'contractor_trial' : null, trial ? base : 0, base);
  }

  void _mChargeHire(Json d, Json cust, Json job, Json a) {
    final (code, off, base) = _mHireQuote(d, cust, job);
    _mDebit(d, cust['id'] as String, 'hire_fee', base - off, jobId: job['id'] as String, assignmentId: a['id'] as String, offerCode: code, offerPaise: off);
    a['nonce'] ??= _id('n'); // the contractor reads a daily start code off the roster, like a paid hire
  }

  bool _mDayDue(Json d, Json a, String day) {
    final j = _row(d, 'jobs', a['job_id'] as String);
    if (a['item_id'] == null || !_mIsCash(j)) return false;
    final charged = _mList(_mm(d), 'txns').cast<Map>().any((t) => t['assignment_id'] == a['id'] && t['kind'] == 'day_fee' && t['day'] == day);
    return MoneyRules.dayFeeDue(workedDays: _mWorked(d, a), day: day, daysPlanned: (a['days'] as int?) ?? 1, alreadyCharged: charged);
  }

  (String?, int, int) _mDayQuote(Json d, Json a) {
    final j = _row(d, 'jobs', a['job_id'] as String);
    final cust = _user(d, j['customer_id'] as String);
    final base = MoneyRules.dayFee(_mJobCity(d, j));
    final trial = _mTrial(d, cust, j);
    return (trial ? 'contractor_trial' : null, trial ? base : 0, base);
  }

  void _mPrecheckDay(Json d, Json a, String day, {required bool forWorker}) {
    if (!_mDayDue(d, a, day)) return;
    final (_, off, base) = _mDayQuote(d, a);
    final cid = _row(d, 'jobs', a['job_id'] as String)['customer_id'] as String;
    if (_mBalance(d, cid) < MoneyRules.withGst(base - off)) _err(forWorker ? 'err.site_wallet_low' : 'err.wallet_low');
  }

  /// Call BEFORE the new attendance row is added.
  void _mChargeDay(Json d, Json a, String day, {bool allowNegative = false}) {
    if (!_mDayDue(d, a, day)) return;
    final (code, off, base) = _mDayQuote(d, a);
    final j = _row(d, 'jobs', a['job_id'] as String);
    _mDebit(d, j['customer_id'] as String, 'day_fee', base - off, jobId: j['id'] as String, assignmentId: a['id'] as String, day: day,
        offerCode: code, offerPaise: off, allowNegative: allowNegative);
  }

  List<Json> _mConfirms(Json d, Json a) {
    final j = _row(d, 'jobs', a['job_id'] as String);
    if (a['item_id'] == null || !_mIsCash(j)) return const [];
    final wage = _row(d, 'bids', a['bid_id'] as String)['price'] as num;
    final got = {
      for (final c in _mList(_mm(d), 'confirms').cast<Map>().where((c) => c['assignment_id'] == a['id'])) c['day'] as String: c['status'] as String
    };
    final days = _mWorked(d, a).toList()..sort((x, y) => y.compareTo(x));
    return [for (final day in days) {'day': day, 'amount_inr': wage, 'status': got[day]}];
  }

  (int, int) _mPayFacts(Json d, String customerId) {
    var paid = 0, notPaid = 0;
    for (final c in _mList(_mm(d), 'confirms').cast<Map>()) {
      final a = _t(d, 'assignments')[c['assignment_id']] as Map?;
      if (a == null || (_t(d, 'jobs')[a['job_id']] as Map?)?['customer_id'] != customerId) continue;
      if (c['status'] == 'paid') paid++;
      if (c['status'] == 'not_paid') notPaid++;
    }
    return (paid, notPaid);
  }

  bool _mPaysDigitally(Json d, String customerId) =>
      _mPays(d, {customerId}, states: _paid).any((x) => x.$2['kind'] == 'team');

  bool _mInsured(Json d, Json j) {
    if (!MoneyRules.insuranceEnabled) return false;
    final asg = _all(d, 'assignments').where((a) => a['job_id'] == j['id'] && a['released_at'] == null).toList();
    if (_mIsCash(j)) return asg.isNotEmpty;
    return asg.any((a) => _paid.contains(_paymentFor(d, a['id'] as String)?['state']));
  }

  /// Demo time travel for a team site ([DemoApi.demoSkipTime]): moves every hire's payment, check-ins, fee-wallet
  /// entries and wage answers [by] into the past (so trial expiry and "the next day" can be shown and tested).
  void _mSkipTime(Json d, String jobId, Duration by) {
    String back(Object? iso) => DateTime.parse(iso as String).subtract(by).toIso8601String();
    String backDay(Object? day) => _mDay(DateTime.parse(day as String).subtract(by));
    final aids = {for (final a in _asgOf(d, jobId)) a['id'] as String};
    for (final a in _asgOf(d, jobId)) {
      for (final k in ['worker_done_at', 'completed_at', 'started_at']) {
        if (a[k] is String) a[k] = back(a[k]);
      }
      final p = _paymentFor(d, a['id'] as String);
      for (final k in ['created_at', 'paid_at', 'released_at']) {
        if (p != null && p[k] is String) p[k] = back(p[k]);
      }
    }
    for (final x in (d['attendance'] as List).cast<Map>().where((x) => aids.contains(x['assignment_id']))) {
      if (x['in'] is String) x['in'] = back(x['in']);
      if (x['out'] is String) x['out'] = back(x['out']);
    }
    for (final t in _mList(_mm(d), 'txns').cast<Map>().where((t) => t['job_id'] == jobId)) {
      if (t['at'] is String) t['at'] = back(t['at']);
      if (t['day'] is String) t['day'] = backDay(t['day']);
    }
    for (final c in _mList(_mm(d), 'confirms').cast<Map>().where((c) => aids.contains(c['assignment_id']))) {
      if (c['day'] is String) c['day'] = backDay(c['day']);
    }
  }

  // ------------------------------------------------------------------ API
  Future<Json> _mCityConfig(String? city) async {
    await _lag();
    return MoneyRules.city(city).toJson(city: city);
  }

  Future<Json> _mOffers() async {
    await _lag();
    final d = await _d;
    final me = _user(d);
    final mine = _mPays(d, {me['id'] as String});
    var first = mine.isEmpty && !_mHasWalletHire(d, {me['id'] as String});
    final peers = _mPeers(d, me);
    if (first && peers.isNotEmpty && _mPays(d, peers).any((x) => x.$1['offer_code'] == 'first_booking')) first = false;
    final until = me['ctype'] == 'contractor' ? _mTrialUntil(d, me) : null;
    return {
      'first_booking': first, 'first_booking_cap_inr': MoneyRules.firstBookingCapPaise ~/ 100, 'second_booking_inr': MoneyRules.secondBookingPaise ~/ 100,
      'contractor_trial_days': MoneyRules.contractorTrialDays, 'contractor_trial_until': until?.toIso8601String(),
      if (me['ctype'] == 'contractor') 'contractor_trial_active': until == null || DateTime.now().isBefore(until),
    };
  }

  Future<Json> _mWallet() async {
    await _lag();
    final d = await _d;
    return _mWalletView(d, _me ?? _err('err.unauthorized'));
  }

  Future<Json> _mTopup(int amountInr) async {
    await _lag();
    if (amountInr < MoneyRules.walletMinInr || amountInr > MoneyRules.walletMaxInr) _err('err.wallet_topup_range');
    final d = await _d;
    final uid = _me ?? _err('err.unauthorized');
    _mMap(_mm(d), 'wallets')[uid] = _mBalance(d, uid) + amountInr * 100;
    _mList(_mm(d), 'txns').add(<String, dynamic>{'id': _id('t'), 'user': uid, 'kind': 'topup', 'amount_paise': amountInr * 100, 'fee_paise': 0,
      'gst_paise': 0, 'offer_code': null, 'offer_paise': 0, 'job_id': null, 'assignment_id': null, 'day': null, 'at': _now()});
    await _save();
    return {'provider': 'mock', ..._mWalletView(d, uid)};
  }

  Future<Json> _mSetWageMode(String jobId, String mode) async {
    await _lag();
    final d = await _d;
    final j = _row(d, 'jobs', jobId);
    if (j['customer_id'] != _me) _err('err.not_your_job');
    if (j['kind'] != 'team' || (mode != 'cash' && mode != 'escrow')) _err('err.validation');
    final cust = _user(d);
    final cur = (j['wage_mode'] as String?) ?? 'escrow';
    if (cur != mode) {
      final active = _asgOf(d, jobId).where((a) => a['released_at'] == null).toList();
      if (mode == 'cash') {
        if (MoneyRules.cashBlocked(_mOpenUnpaid(d, _me!))) _err('err.cash_blocked');
        final pays = [for (final a in active) _paymentFor(d, a['id'] as String)];
        if (pays.any((p) => p != null && p['state'] != 'created')) _err('err.wage_mode_locked');
        final (_, off, base) = _mHireQuote(d, cust, j);
        if (MoneyRules.withGst(base - off) * active.length > _mBalance(d, _me!)) _err('err.wallet_low');
        for (final a in active) {
          _f2FreeCredit(d, a);
          final p = _paymentFor(d, a['id'] as String);
          if (p != null) _t(d, 'payments').remove(p['id']);
        }
        j['wage_mode'] = 'cash';
        for (final a in active) {
          _mChargeHire(d, cust, j, a);
        }
      } else {
        if (_mList(_mm(d), 'txns').cast<Map>().any((t) => t['job_id'] == jobId && t['kind'] == 'hire_fee')) _err('err.wage_mode_locked');
        j['wage_mode'] = 'escrow';
      }
    }
    await _save();
    return {'wage_mode': j['wage_mode'] ?? 'escrow', 'wallet': _mWalletView(d, _me!)};
  }

  Future<Json> _mMarkPresent(String jobId, String assignmentId) async {
    await _lag();
    final d = await _d;
    final j = _row(d, 'jobs', jobId);
    final a = _row(d, 'assignments', assignmentId);
    if (j['customer_id'] != _me || a['job_id'] != jobId || a['item_id'] == null) _err('err.not_your_job');
    _requirePaid(d, a);
    final day = _mDay(DateTime.now());
    if (_mWorked(d, a).contains(day)) return {'ok': true, 'already': true};
    _mPrecheckDay(d, a, day, forWorker: false);
    _mChargeDay(d, a, day);
    (d['attendance'] as List).add(<String, dynamic>{'assignment_id': a['id'], 'in': _now(), 'out': null, 'offline': false, 'geofence_ok': true,
      'client_ref': _id('cr'), 'selfie': null, 'code_status': 'verified'});
    _startNow(d, a);
    await _save();
    return {'ok': true, 'already': false};
  }

  Future<Json> _mWageConfirm(String assignmentId, String day, bool paid) async {
    await _lag();
    final d = await _d;
    final a = _row(d, 'assignments', assignmentId);
    if (a['worker_id'] != _me) _err('err.forbidden');
    final j = _row(d, 'jobs', a['job_id'] as String);
    if (a['item_id'] == null || !_mIsCash(j)) _err('err.validation');
    if (!_mWorked(d, a).contains(day)) _err('err.not_checked_in');
    final m = _mm(d);
    final confirms = _mList(m, 'confirms');
    final wage = _row(d, 'bids', a['bid_id'] as String)['price'] as num;
    final Map? found = confirms.cast<Map>().where((x) => x['assignment_id'] == assignmentId && x['day'] == day).firstOrNull;
    final Map c = found ?? <String, dynamic>{'assignment_id': assignmentId, 'day': day, 'status': 'paid', 'amount_inr': wage, 'complaint_id': null};
    if (found == null) confirms.add(c);
    final complaints = _mList(m, 'complaints').cast<Map>();
    if (paid) {
      c['status'] = 'paid';
      final cid = c['complaint_id'];
      for (final x in complaints.where((x) => x['id'] == cid)) {
        x['status'] = 'resolved';
      }
    } else if (c['status'] != 'not_paid' || c['complaint_id'] == null) {
      c['status'] = 'not_paid';
      final id = _id('cc');
      _mList(m, 'complaints').add(<String, dynamic>{'id': id, 'assignment_id': assignmentId, 'customer_id': j['customer_id'], 'worker_id': _me,
        'day': day, 'status': 'open', 'reason': 'Cash wage not paid for $day: Rs $wage', 'at': _now()});
      c['complaint_id'] = id;
      _notify(d, j['customer_id'] as String?, 'wage_unpaid', jobId: j['id'] as String?, assignmentId: assignmentId, withUser: _me,
          title: 'Worker says wage not paid', text: 'Please pay today.', titleHi: 'मज़दूर कह रहा है पैसा नहीं मिला', textHi: 'कृपया आज ही पैसे दें।');
    }
    await _save();
    return {'day': day, 'status': c['status'], 'confirms': _mConfirms(d, a)};
  }

  Future<Json> _mSetGstin(String gstin) async {
    await _lag();
    final g = normalizeGstin(gstin);
    if (g.isNotEmpty && !validGstin(g)) _err('err.gstin_invalid');
    final d = await _d;
    final map = _mMap(_mm(d), 'gstin');
    if (g.isEmpty) {
      map.remove(_me);
    } else {
      map[_me!] = g;
    }
    await _save();
    return {'ok': true, 'gstin': g.isEmpty ? null : g};
  }

  Json _mInsurance(Json d, String workerId) {
    final days = <String>{};
    for (final a in _all(d, 'assignments').where((a) => a['worker_id'] == workerId)) {
      days.addAll(_mWorked(d, a));
    }
    return {'enabled': MoneyRules.insuranceEnabled, 'partner_live': MoneyRules.insurancePartnerLive, 'cover_inr': MoneyRules.insuranceCoverInr,
      'support_phone': '+917973493558', 'pmsby_premium_inr': MoneyRules.pmsbyPremiumInr, 'insured_days': days.length};
  }
}
