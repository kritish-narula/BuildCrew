part of 'demo_api.dart';

/// Demo twin of backend/app/domain/{availability,referrals,billing}.py (worker availability calendar, referrals, GST bills).
/// Everything lives under `d['f2']` (created lazily, so older saved demo data keeps working):
///   avail:   {workerId: {yyyy-mm-dd: {state}}}      manual overrides only; days booked by a hire are DERIVED from the assignments
///   codes:   {userId: code}      refs: [{id, referrer, referee, code, role, status, referrer_inr, referee_inr, at}]
///   credits: [{id, user, kind, amount, payment_id}]      bills: {seq: {fy: n}, issued: {'job|asg': {no, at}}}
extension _DemoFeat2 on DemoApi {
  Json _f2m(Json parent, String key) => (parent.putIfAbsent(key, () => <String, dynamic>{}) as Map).cast<String, dynamic>();
  List _f2l(Json parent, String key) => parent.putIfAbsent(key, () => <dynamic>[]) as List;

  /// Lazy sample data (mirrors backend/app/seed.py): a few busy days, invites for Ramesh, a contractor GSTIN.
  Json _f2(Json d) {
    final f = _f2m(d, 'f2');
    if (f['seeded'] == true) return f;
    f['seeded'] = true;
    final today = dateOnly(DateTime.now());
    final avail = _f2m(f, 'avail');
    void set(String w, int off, String state) {
      if (_t(d, 'users')[w] == null) return;
      _f2m(avail, w)[dayKey(today.add(Duration(days: off)))] = {'state': state};
    }
    set('w2', 4, 'busy');
    set('w2', 5, 'half_am');
    set('w4', 3, 'busy');
    set('w5', 6, 'busy');
    set('w7', 4, 'half_pm');
    for (final u in ['c1', 'c2', 'c3', 'w1']) {
      if (_t(d, 'users')[u] != null) _f2Code(d, u);
    }
    final w1 = _t(d, 'users')['w1'];
    if (w1 != null) {
      final refs = _f2l(f, 'refs');
      final code = _f2Code(d, 'w1');
      for (final (id, status, paid) in [('w9', 'joined', 0), ('w10', 'first_job_done', 0), ('w11', 'reward_paid', 50)]) {
        if (_t(d, 'users')[id] == null) continue;
        refs.add({'id': _id('r'), 'referrer': 'w1', 'referee': id, 'code': code, 'role': 'worker', 'status': status, 'referrer_inr': paid,
          'referee_inr': paid, 'at': DateTime.now().subtract(const Duration(days: 6)).toIso8601String()});
        if (paid > 0) {
          _f2l(f, 'credits')
            ..add({'id': _id('k'), 'user': 'w1', 'kind': 'worker_referral', 'amount': paid, 'payment_id': null, 'at': _now()})
            ..add({'id': _id('k'), 'user': id, 'kind': 'worker_referral', 'amount': paid, 'payment_id': null, 'at': _now()});
        }
      }
    }
    final c2 = _t(d, 'users')['c2'];
    if (c2 != null && !(c2 as Map).containsKey('gstin')) { // sample only, never over what the user typed
      c2['gstin'] = '27AABCD1234E1Z5';
      c2['billing_address'] = 'Office 3, Kothrud Industrial Estate, Pune 411038';
    }
    return f;
  }

  // ------------------------------------------------------------ availability
  DateTime _f2JobDay(Json j) {
    final s = DateTime.tryParse((j['scheduled_for'] as String?) ?? '')?.toLocal();
    return s != null ? dateOnly(s) : (DateTime.tryParse('${j['start_date']}') ?? dateOnly(DateTime.now()));
  }

  /// Days (yyyy-MM-dd) a worker is booked by active hires (single job: its day; team member: planned days from the start date).
  Set<String> _f2Hired(Json d, String wid) {
    final today = dateOnly(DateTime.now());
    final out = <String>{};
    for (final a in _all(d, 'assignments')) {
      if (a['worker_id'] != wid || a['released_at'] != null || a['kind'] == 'refix') continue;
      final j = _t(d, 'jobs')[a['job_id']] as Map?;
      if (j == null || (j['status'] != 'assigned' && j['status'] != 'in_progress')) continue;
      final start = _f2JobDay(j.cast<String, dynamic>());
      final n = a['item_id'] == null ? 1 : ((a['days'] as int?) ?? 1);
      for (var i = 0; i < n; i++) {
        final day = start.add(Duration(days: i));
        if (!day.isBefore(today)) out.add(dayKey(day));
      }
    }
    return out;
  }

  /// What the worker or a hire explicitly set for [day] (null = default).
  String? _f2Explicit(Json d, String wid, DateTime day) {
    if (_f2Hired(d, wid).contains(dayKey(day))) return 'busy';
    return ((_f2m(_f2m(_f2(d), 'avail'), wid)[dayKey(day)] as Map?)?['state']) as String?;
  }

  String _f2StateOn(Json d, String wid, DateTime day, {Set<String>? hired}) {
    final key = dayKey(day);
    final booked = (hired ?? _f2Hired(d, wid)).contains(key);
    if (booked) return 'busy';
    if (key == dayKey(DateTime.now()) && _user(d, wid)['online'] == true) return 'available'; // the online switch wins for "now"
    return ((_f2m(_f2m(_f2(d), 'avail'), wid)[key] as Map?)?['state'] as String?) ?? defaultAvailState(day);
  }

  Map<String, String> _f2AvailMap(Json d, String wid) {
    final today = dateOnly(DateTime.now());
    final hired = _f2Hired(d, wid);
    return {for (var i = 0; i < kAvailHorizonDays; i++) dayKey(today.add(Duration(days: i))): _f2StateOn(d, wid, today.add(Duration(days: i)), hired: hired)};
  }

  Json _f2AvailJson(Json d, String wid) {
    final today = dateOnly(DateTime.now());
    final hired = _f2Hired(d, wid);
    final manual = _f2m(_f2m(_f2(d), 'avail'), wid);
    return {
      'horizon_days': kAvailHorizonDays, 'online': _user(d, wid)['online'] == true,
      'days': [
        for (var i = 0; i < kAvailHorizonDays; i++)
          () {
            final day = today.add(Duration(days: i)), key = dayKey(day);
            final booked = hired.contains(key), has = manual[key] != null;
            return {'day': key, 'state': _f2StateOn(d, wid, day, hired: hired), 'source': booked ? 'job' : (has ? 'manual' : 'default'), 'default': !booked && !has};
          }()
      ],
    };
  }

  Future<Json> _f2MyAvailability() async {
    await _lag();
    final d = await _d;
    return _f2AvailJson(d, _me ?? _err('err.unauthorized'));
  }

  Future<Json> _f2SetAvailability(List<Json> days) async {
    await _lag();
    final d = await _d;
    final wid = _me ?? _err('err.unauthorized');
    final today = dateOnly(DateTime.now());
    final last = today.add(const Duration(days: kAvailHorizonDays - 1));
    final hired = _f2Hired(d, wid);
    for (final x in days) {
      final day = parseDay(x['day'] as String);
      if (!kAvailStates.contains(x['state'])) _err('err.validation');
      if (day.isBefore(today) || day.isAfter(last)) _err('err.avail_range');
    }
    final manual = _f2m(_f2m(_f2(d), 'avail'), wid);
    for (final x in days) {
      final day = parseDay(x['day'] as String), key = dayKey(day);
      if (hired.contains(key)) _err('err.day_booked');
      if (x['state'] == defaultAvailState(day)) {
        manual.remove(key);
      } else {
        manual[key] = {'state': x['state']};
      }
    }
    await _save();
    return _f2AvailJson(d, wid);
  }

  // ------------------------------------------------------------ referrals
  String _f2Code(Json d, String uid) {
    final codes = _f2m(_f2(d), 'codes');
    final have = codes[uid] as String?;
    if (have != null) return have;
    final u = _user(d, uid);
    String code;
    do {
      code = makeReferralCode(u['name'] as String?, u['role'] as String, _rnd.nextInt(90));
    } while (codes.values.contains(code));
    codes[uid] = code;
    return code;
  }

  bool _f2HasDoneWork(Json d, Json u) {
    if (u['role'] == 'worker') return ((u['completed'] as int?) ?? 0) > 0 || _all(d, 'assignments').any((a) => a['worker_id'] == u['id']);
    return _all(d, 'jobs').any((j) => j['customer_id'] == u['id'] && j['status'] != 'open' && j['status'] != 'bidding' && j['status'] != 'cancelled');
  }

  int _f2Paid(Json d, String referrer) =>
      _f2l(_f2(d), 'refs').cast<Map>().where((r) => r['referrer'] == referrer && r['status'] == 'reward_paid' && ((r['referrer_inr'] as num?) ?? 0) > 0).length;

  /// Mirror of referrals.apply_code. Throws `err.referral_*`.
  Json _f2Apply(Json d, Json referee, String raw, String? device) {
    final f = _f2(d);
    final code = normalizeReferralCode(raw);
    final codes = _f2m(f, 'codes');
    final referrerId = codes.entries.where((e) => e.value == code).map((e) => e.key).firstOrNull;
    if (!looksLikeReferralCode(code) || referrerId == null) _err('err.referral_invalid');
    final referrer = _user(d, referrerId);
    final refs = _f2l(f, 'refs').cast<Map>();
    final dev = (device ?? '').isEmpty ? null : device;
    final block = referralBlocker(
      referrerId: referrerId, refereeId: referee['id'] as String, referrerRole: referrer['role'] as String, refereeRole: referee['role'] as String,
      alreadyReferred: refs.any((r) => r['referee'] == referee['id']), hasDoneWork: _f2HasDoneWork(d, referee),
      referrerDevice: referrer['device'] as String?, refereeDevice: dev, deviceAlreadyReferred: dev != null && refs.any((r) => r['device'] == dev));
    if (block != null) _err(block);
    if (dev != null && referee['device'] == null) referee['device'] = dev;
    final role = referee['role'] as String;
    final r = referralRules(role);
    final ref = <String, dynamic>{'id': _id('r'), 'referrer': referrerId, 'referee': referee['id'], 'code': code, 'role': role, 'status': 'joined',
      'referrer_inr': 0, 'referee_inr': 0, 'device': dev, 'at': _now()};
    refs.add(ref);
    if (role == 'customer') _f2l(f, 'credits').add({'id': _id('k'), 'user': referee['id'], 'kind': 'new_customer_discount', 'amount': r.refereeInr, 'payment_id': null, 'at': _now()});
    return ref;
  }

  /// A payment of [a]'s job was released: pay the referral once, on the friend's first completed job.
  void _f2OnJobDone(Json d, Json a) {
    if (a['kind'] == 'refix') return;
    final f = _f2(d);
    final job = _row(d, 'jobs', a['job_id'] as String);
    for (final uid in [a['worker_id'] as String, job['customer_id'] as String]) {
      final ref = _f2l(f, 'refs').cast<Map>().where((r) => r['referee'] == uid && r['status'] == 'joined').firstOrNull;
      if (ref == null) continue;
      final pay = referralPayout(ref['role'] as String, _f2Paid(d, ref['referrer'] as String));
      final credits = _f2l(f, 'credits');
      ref['referrer_inr'] = pay.referrer;
      ref['referee_inr'] = pay.referee;
      if (ref['role'] == 'worker') {
        credits.add({'id': _id('k'), 'user': uid, 'kind': 'worker_referral', 'amount': pay.referee, 'payment_id': null, 'at': _now()});
        if (pay.referrer > 0) credits.add({'id': _id('k'), 'user': ref['referrer'], 'kind': 'worker_referral', 'amount': pay.referrer, 'payment_id': null, 'at': _now()});
      } else if (pay.referrer > 0) {
        credits.add({'id': _id('k'), 'user': ref['referrer'], 'kind': 'customer_referral', 'amount': pay.referrer, 'payment_id': null, 'at': _now()});
      }
      ref['status'] = 'reward_paid';
    }
  }

  num _f2WorkerCredit(Json d, String wid) =>
      _f2l(_f2(d), 'credits').cast<Map>().where((c) => c['user'] == wid && c['kind'] == 'worker_referral').fold<num>(0, (s, c) => s + (c['amount'] as num));

  List<Map> _f2FreeCredits(Json d, String customerId) => _f2l(_f2(d), 'credits').cast<Map>()
      .where((c) => c['user'] == customerId && (c['kind'] == 'new_customer_discount' || c['kind'] == 'customer_referral') && c['payment_id'] == null).toList();

  // On accept: the referral credit (one per job, never more than the quote) is weighed against the launch offer in
  // demo_money.dart `_mNewPayment` - whichever is larger applies, never both. BuildCrew absorbs it.

  void _f2FreeCredit(Json d, Json a) {
    final p = _paymentFor(d, a['id'] as String);
    if (p == null) return;
    for (final c in _f2l(_f2(d), 'credits').cast<Map>().where((c) => c['payment_id'] == p['id'])) {
      c['payment_id'] = null;
    }
  }

  Json _f2ReferralView(Json d, Json u) {
    final f = _f2(d);
    final uid = u['id'] as String, role = u['role'] as String;
    final code = _f2Code(d, uid);
    final items = [
      for (final r in _f2l(f, 'refs').cast<Map>().where((r) => r['referrer'] == uid))
        {'name': _t(d, 'users')[r['referee']] == null ? '—' : (_user(d, r['referee'] as String)['name'] ?? '—'), 'status': r['status'],
          'reward_inr': r['referrer_inr'] ?? 0, 'at': r['at']}
    ]..sort((a, b) => (b['at'] as String).compareTo(a['at'] as String));
    final mine = _f2l(f, 'refs').cast<Map>().where((r) => r['referee'] == uid).firstOrNull;
    final r = referralRules(role);
    num sum(Iterable<Map> it) => it.fold<num>(0, (s, x) => s + (x['reward_inr'] as num));
    return {
      'code': code, 'link': referralLink(code), 'role': role, 'max_rewards': kReferralMaxRewards,
      'rules': {'referrer_inr': r.referrerInr, 'referee_inr': r.refereeInr, 'kind': r.kind},
      'invited': items.length, 'joined': items.where((i) => i['status'] == 'joined').length,
      'first_job_done': items.where((i) => i['status'] == 'first_job_done').length, 'rewarded': items.where((i) => i['status'] == 'reward_paid').length,
      'earned_inr': sum(items.cast<Map>()) + (mine != null && role == 'worker' ? (mine['referee_inr'] as num) : 0),
      'pending_credit_inr': role == 'customer' ? _f2FreeCredits(d, uid).fold<num>(0, (s, c) => s + (c['amount'] as num)) : 0,
      'referred_by': mine == null ? null : _user(d, mine['referrer'] as String)['name'],
      'can_apply': mine == null && !_f2HasDoneWork(d, u), 'items': items,
    };
  }

  Future<Json> _f2MyReferral() async {
    await _lag();
    final d = await _d;
    final v = _f2ReferralView(d, _user(d));
    await _save();
    return v;
  }

  Future<Json> _f2ApplyReferral(String code) async {
    await _lag();
    final d = await _d;
    final ref = _f2Apply(d, _user(d), code, null);
    await _save();
    return {'ok': true, 'status': ref['status'], 'role': ref['role']};
  }

  // ------------------------------------------------------------ billing details
  Future<Json> _f2BillingDetails() async {
    final d = await _d;
    _f2(d);
    final u = _user(d);
    return {'business_name': u['org'], 'gstin': u['gstin'], 'billing_address': u['billing_address']};
  }

  Future<Json> _f2SetBillingDetails({String? businessName, String? gstin, String? billingAddress}) async {
    await _lag();
    final d = await _d;
    final u = _user(d);
    if (gstin != null) {
      if (gstin.trim().isNotEmpty && !validGstin(gstin)) _err('err.gstin_invalid');
      u['gstin'] = gstin.trim().isEmpty ? null : normalizeGstin(gstin);
    }
    if (billingAddress != null) u['billing_address'] = billingAddress.trim().isEmpty ? null : billingAddress.trim();
    if (businessName != null) u['org'] = businessName.trim().isEmpty ? null : businessName.trim();
    await _save();
    return {'business_name': u['org'], 'gstin': u['gstin'], 'billing_address': u['billing_address']};
  }

  // ------------------------------------------------------------ bills (mirror of billing.build_bill)
  int _f2P(num inr) => (inr * 100).round();

  Future<Json> _f2JobBill(String jobId, {String? assignmentId}) async {
    await _lag();
    final d = await _d;
    final f = _f2(d);
    final job = _row(d, 'jobs', jobId);
    if (job['customer_id'] != _me) _err('err.not_found');
    final isTeam = job['kind'] == 'team';
    Json? only;
    if (assignmentId != null) {
      only = _row(d, 'assignments', assignmentId);
      if (only['job_id'] != jobId) _err('err.not_found');
      if (!isTeam) only = null;
    }
    // v3: a job cancelled after the worker arrived still gets a bill for the fees BuildCrew kept
    final single = _assignmentFor(d, jobId) ??
        _all(d, 'assignments').where((a) => a['job_id'] == jobId && a['release_reason'] == 'cancelled_after_arrival').firstOrNull;
    final asgs = only != null ? [only] : (isTeam ? _asgOf(d, jobId) : [if (single != null) single]);
    final labourLines = <Json>[];
    var visit = 0, price = 0;
    Json? direct;
    var labour = 0, labGst = 0, labGstBase = 0, labBp = 0, base = 0, offer = 0, feeSum = 0, feeGst = 0, urgent = 0, card = 0, discount = 0, total = 0, n = 0;
    final offerCodes = <String>{};
    Json? first;
    for (final a in asgs) {
      final p = _paymentFor(d, a['id'] as String);
      if (p == null || !const ['held', 'released', 'split'].contains(p['state'])) continue;
      final paid = _f2P((p['amount'] as num) - ((p['refund'] as num?) ?? 0));
      if (paid <= 0) continue;
      final bid = _row(d, 'bids', a['bid_id'] as String);
      final bidPrice = _f2P(bid['price'] as num);
      var lab = _f2P((p['labour'] as num?) ?? (p['payout'] as num));
      final adv = _p3Adv(p);
      int qty, rate;
      String unit;
      if (adv) {
        // only what went through BuildCrew: the advance (less any refund) - derived so the bill always adds up
        final v = _f2P((p['visiting_fee'] as num?) ?? 0);
        final rest = _f2P((p['labour_gst'] as num?) ?? 0) + _f2P((p['base_fee'] as num?) ?? 0) - _f2P((p['offer'] as num?) ?? 0) + v +
            _f2P((p['fee_gst'] as num?) ?? 0) + _f2P((p['urgent_fee'] as num?) ?? 0) - _f2P((p['discount'] as num?) ?? 0) + _f2P((p['card'] as num?) ?? 0);
        price += lab;
        visit += v;
        final bal = _f2P((p['balance'] as num?) ?? 0);
        if (bal > 0 && a['released_at'] == null) {
          direct = {'amount_paise': bal, 'worker': _user(d, a['worker_id'] as String)['name'] ?? 'Worker', 'state': _p3State(p),
            'method': p['bal_method'], 'utr': p['bal_utr'], 'marked_at': p['bal_marked_at'],
            'note': 'Paid directly to worker: Rs ${MoneyRules.inr(bal)} (outside BuildCrew, not part of this bill)'};
        }
        lab = paid - rest;
        unit = 'advance';
        qty = 1;
        rate = lab;
      } else if (a['item_id'] != null) {
        unit = 'day';
        rate = bidPrice;
        qty = rate > 0 ? max(1, lab ~/ rate) : ((a['days'] as int?) ?? 1);
      } else {
        unit = 'job';
        qty = 1;
        rate = lab;
      }
      final item = a['item_id'] == null ? null : (job['items'] as List).cast<Map>().firstWhere((x) => x['id'] == a['item_id']);
      final trades = item != null ? [item['trade'] as String] : ({for (final it in (job['items'] as List).cast<Map>()) it['trade'] as String}.toList()..sort());
      final wname = _user(d, a['worker_id'] as String)['name'] ?? 'Worker';
      labourLines.add({'kind': adv ? 'advance' : 'labour', 'worker': wname, 'trade': trades.join(', '), 'qty': qty,
        'unit': unit, 'rate_paise': rate, 'amount_paise': lab,
        if (adv) ...{'price_paise': _f2P((p['labour'] as num?) ?? 0), 'advance_pct': MoneyRules.advancePct,
          'description': 'Advance held for $wname (${MoneyRules.advancePct}% of Rs ${p['labour']}), passed on to the worker'}});
      final lg = _f2P((p['labour_gst'] as num?) ?? 0);
      labour += lab;
      labGst += lg;
      if (lg > 0) labGstBase += adv ? _f2P((p['labour'] as num?) ?? 0) : lab;
      if (lg > 0) labBp = max(labBp, ((p['labour_gst_bp'] as num?) ?? MoneyRules.labourGstDefaultBp).toInt()); // rate stored on the payment
      base += _f2P((p['base_fee'] as num?) ?? (p['fee'] as num));
      offer += _f2P((p['offer'] as num?) ?? 0);
      if (p['offer_code'] != null) offerCodes.add(p['offer_code'] as String);
      feeSum += _f2P(p['fee'] as num);
      feeGst += _f2P((p['fee_gst'] as num?) ?? 0);
      urgent += _f2P((p['urgent_fee'] as num?) ?? 0);
      card += _f2P((p['card'] as num?) ?? 0);
      discount += _f2P((p['discount'] as num?) ?? 0);
      total += paid;
      first ??= p;
      n++;
    }
    if (n == 0) _err('err.bill_not_ready');
    final cust = _user(d);
    final gstin = validGstin(cust['gstin'] as String?) ? cust['gstin'] as String : null;
    // place of supply: the customer's GSTIN state, else the site city's state, else the platform's own state
    final supply = gstin?.substring(0, 2) ?? MoneyRules.city(job['city'] as String?).stateCode ?? kPlatformStateCode;
    final igst = supply != kPlatformStateCode;
    final urgentSplit = gstSplit(urgent, igst: igst);
    final feeLines = MoneyRules.gstLines(feeGst, igst: igst);
    final gst = <String, dynamic>{
      'rate_pct': kGstRatePct, 'type': igst ? 'igst' : 'cgst_sgst', 'inclusive': false,
      'taxable_paise': feeSum + visit + (urgentSplit['taxable_paise'] as int), 'fee_taxable_paise': feeSum + visit, 'fee_gst_paise': feeGst,
      'cgst_paise': feeLines['cgst_paise']! + (urgentSplit['cgst_paise'] as int), 'sgst_paise': feeLines['sgst_paise']! + (urgentSplit['sgst_paise'] as int),
      'igst_paise': feeLines['igst_paise']! + (urgentSplit['igst_paise'] as int), 'base_paise': feeSum + visit + urgent, 'place_of_supply': supply,
      'labour_gst_paise': labGst,
      'labour_gst': labGst == 0
          ? null
          : {...MoneyRules.gstLines(labGst, igst: igst), 'rate_pct': labBp / 100, 'rate_bp': labBp, 'taxable_paise': labGstBase},
    };
    final offerCode = offerCodes.isEmpty ? null : (offerCodes.toList()..sort()).first;
    // bill number: one per (job, worker settlement), sequence per financial year
    final scope = '$jobId|${only?['id'] ?? ''}';
    final issued = _f2m(_f2m(f, 'bills'), 'issued');
    var rec = issued[scope] as Map?;
    if (rec == null) {
      final fy = fiscalYear(DateTime.now());
      final seqs = _f2m(_f2m(f, 'bills'), 'seq');
      final seq = ((seqs[fy] as int?) ?? 0) + 1;
      seqs[fy] = seq;
      rec = {'no': billNumber(fy, seq), 'fy': fy, 'at': _now()};
      issued[scope] = rec;
    }
    final no = rec['no'] as String;
    final paidAt = _all(d, 'payments').where((p) => asgs.any((a) => a['id'] == p['assignment_id']) && p['paid_at'] != null).map((p) => p['paid_at'] as String).fold<String?>(null, (m, x) => m == null || x.compareTo(m) > 0 ? x : m);
    await _save();
    return {
      'bill_no': no, 'date': (rec['at'] as String).substring(0, 10), 'fy': rec['fy'], 'scope': only != null ? 'worker' : (isTeam ? 'team_site' : 'job'),
      'job_id': jobId, 'assignment_id': only?['id'], 'verify_url': billVerifyUrl(no),
      'seller': {'name': 'BuildCrew', 'gstin': null, 'address': null, 'state_code': kPlatformStateCode, 'sac': '998599'},
      'customer': {'name': cust['name'] ?? 'Customer', 'business': cust['org'], 'gstin': gstin, 'billing_address': cust['billing_address'],
        'state_code': gstin?.substring(0, 2)},
      'site_address': job['address'], 'locality': job['locality'],
      'lines': [
        ...labourLines,
        if (labGst > 0)
          {'kind': 'labour_gst', 'description': 'Govt GST on work (${MoneyRules.rateLabel(labBp)}%)', 'amount_paise': labGst, 'rate_bp': labBp},
        {'kind': 'platform_fee', 'description': 'BuildCrew platform fee', 'sac': '998599', 'amount_paise': base},
        if (offer > 0) {'kind': 'offer', 'code': offerCode, 'description': MoneyRules.offerLabelEn[offerCode] ?? 'Offer', 'amount_paise': -offer},
        if (visit > 0) {'kind': 'visiting_fee', 'description': 'Visiting fee', 'sac': '998599', 'amount_paise': visit},
        if (feeGst > 0) {'kind': 'fee_gst', 'description': 'GST $kGstRatePct% on ${visit > 0 ? 'fees' : 'platform fee'}', 'amount_paise': feeGst},
        if (urgent > 0) {'kind': 'urgent_fee', 'description': 'Urgent booking fee (incl. GST)', 'amount_paise': urgent},
        if (discount > 0) {'kind': 'discount', 'description': 'Referral discount', 'amount_paise': -discount},
        if (card > 0) {'kind': 'card_charge', 'description': 'Payment charges (card)', 'amount_paise': card},
      ],
      'labour_paise': labour, 'labour_gst_paise': labGst, 'platform_fee_paise': feeSum, 'base_fee_paise': base, 'offer_paise': offer,
      'fee_gst_paise': feeGst, 'card_charge_paise': card, 'urgent_fee_paise': urgent, 'discount_paise': discount, 'gst': gst, 'total_paise': total,
      'visiting_fee_paise': visit, 'direct_payment': direct, 'price_paise': price > 0 ? price : labour,
      'payment': {'ref': n == 1 && first != null ? 'BC-${(first['id'] as String).toUpperCase()}' : 'BC-TEAM-${jobId.toUpperCase()}', 'method': first?['method'], 'paid_at': paidAt},
      'note': direct != null
          ? 'The advance is held by BuildCrew and passed on to the worker after the balance is confirmed. The balance is paid by '
              'the customer directly to the worker and is outside this bill. \'Govt GST on work\' (on the worker\'s full price) is '
              'charged only for trades notified for it (5% for plumbing / carpentry) when the worker is not GST-registered. '
              'BuildCrew\'s visiting fee and platform fee are shown before GST; 18% GST on them is shown separately.'
          : 'Labour charges are paid in full to the worker. \'Govt GST on work\' is charged only for trades notified for it when the '
              'worker is not GST-registered (5% for plumbing / carpentry); BuildCrew collects and pays it to the government. '
              'BuildCrew\'s platform fee is shown before GST; 18% GST on it is shown separately.',
    };
  }
}
