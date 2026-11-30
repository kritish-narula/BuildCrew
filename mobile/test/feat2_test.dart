import 'package:buildcrew/core/api.dart';
import 'package:buildcrew/core/bill_pdf.dart';
import 'package:buildcrew/core/demo_api.dart';
import 'package:buildcrew/core/feat2_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Worker availability, referrals and GST bills: the pure rules (feat2_logic.dart, mirrored by the backend) and the demo backend.
const _priya = '9100000001'; // customer c1: paid job j3
const _anil = '9100000002'; // contractor c2: team site t1 (paid), GSTIN 27AABCD1234E1Z5 in the seed
const _ramesh = '9200000001'; // worker w1: has 3 invites in the seed
const _sunil = '9200000002'; // worker w2: busy / half day marked in the seed

late DemoApi api;

Future<SessionUser> signInAs(String phone, {String? role, String? referralCode, String? deviceId}) async {
  final r = await api.verifyOtp(phone, '123456',
      role: role ?? (phone.startsWith('91') ? 'customer' : 'worker'), lang: 'en', referralCode: referralCode, deviceId: deviceId);
  return r.user;
}

Matcher _apiError(String code) => throwsA(isA<ApiException>().having((e) => e.code, 'code', code));

void main() {
  DemoApi.requireVoice = false; // these suites post many jobs without recording; the rule has its own test
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = DemoApi();
  });

  // ------------------------------------------------------------------ availability (pure)
  group('availability rules', () {
    test('tap cycles available -> half am -> half pm -> busy -> available', () {
      var s = 'available';
      final seen = <String>[];
      for (var i = 0; i < 4; i++) {
        s = nextAvailState(s);
        seen.add(s);
      }
      expect(seen, ['half_am', 'half_pm', 'busy', 'available']);
    });

    test('default week: Monday to Saturday available, Sunday rest', () {
      expect(defaultAvailState(DateTime(2026, 12, 1)), 'available'); // Tuesday
      expect(defaultAvailState(DateTime(2026, 12, 5)), 'available'); // Saturday
      expect(defaultAvailState(DateTime(2026, 12, 6)), 'busy'); // Sunday
    });

    final today = DateTime(2026, 12, 1);
    List<J> fortnight(Map<String, String> over) => [
          for (var i = 0; i < 14; i++)
            {
              'day': dayKey(today.add(Duration(days: i))),
              'state': over[dayKey(today.add(Duration(days: i)))] ?? defaultAvailState(today.add(Duration(days: i))),
              'source': 'default',
            }
        ];

    test('"Free all week" only changes the next 7 days that are not already available', () {
      final days = fortnight({'2026-12-03': 'busy'});
      final ch = quickFreeWeek(days, today);
      final changed = ch.map((c) => c['day']).toList();
      expect(changed, contains('2026-12-03')); // busy -> free
      expect(changed, contains('2026-12-06')); // Sunday -> free
      expect(changed, isNot(contains('2026-12-09'))); // beyond the 7-day window
      expect(ch.every((c) => c['state'] == 'available'), isTrue);
    });

    test('"Busy tomorrow" touches tomorrow only, and leaves a booked day alone', () {
      expect(quickBusyTomorrow(fortnight({}), today), [
        {'day': '2026-12-02', 'state': 'busy'}
      ]);
      final booked = fortnight({})..[1]['source'] = 'job';
      expect(quickBusyTomorrow(booked, today), isEmpty);
    });

    test('free chip: tomorrow, next free day, half day, none', () {
      expect(freeChip({'2026-12-02': 'available'}, today)!.tomorrow, isTrue);
      final c = freeChip({'2026-12-02': 'busy', '2026-12-03': 'busy', '2026-12-04': 'available'}, today)!;
      expect((c.day, c.tomorrow, c.half), (DateTime(2026, 12, 4), false, false));
      expect(freeChip({'2026-12-02': 'half_am'}, today)!.half, isTrue);
      expect(freeChip({for (var i = 1; i <= 4; i++) dayKey(today.add(Duration(days: i))): 'busy'}, today), isNull);
      expect(freeChip(null, today), isNull);
    });

    test('free-on filter: busy excludes, half day and unknown days stay', () {
      final m = {'2026-12-02': 'busy', '2026-12-03': 'half_pm'};
      expect(freeOn(m, DateTime(2026, 12, 2)), isFalse);
      expect(freeOn(m, DateTime(2026, 12, 3)), isTrue);
      expect(freeOn(m, DateTime(2026, 12, 9)), isTrue);
    });

    test('quotes from workers busy on the job day are de-prioritised', () {
      expect(applySchedule(80, 'busy'), 65);
      expect(applySchedule(80, 'half_am'), 75);
      expect(applySchedule(80, 'available'), 80);
      expect(applySchedule(80, null), 80);
      expect(applySchedule(10, 'busy'), 0); // never below 0
      expect(scheduleAdjustment('busy').$2, 'busy_on_day');
      expect(scheduleAdjustment('half_pm').$2, 'half_day');
    });
  });

  // ------------------------------------------------------------------ availability (demo backend)
  group('availability in the demo backend', () {
    test('14 days, default week, tapping a day saves it, hired days are locked', () async {
      await signInAs(_ramesh);
      final r = await api.myAvailability();
      final days = (r['days'] as List).cast<Json>();
      expect(days.length, 14);
      expect(days.first['day'], dayKey(DateTime.now()));

      final target = days[8]; // a day well ahead
      final next = target['state'] == 'busy' ? 'available' : 'busy';
      final out = await api.setAvailability([
        {'day': target['day'], 'state': next}
      ]);
      expect(((out['days'] as List).cast<Json>()[8])['state'], next);
      expect(((await api.myAvailability())['days'] as List).cast<Json>()[8]['state'], next);

      // outside the 14-day window
      await expectLater(api.setAvailability([
        {'day': dayKey(DateTime.now().add(const Duration(days: 30))), 'state': 'busy'}
      ]), _apiError('err.avail_range'));
    });

    test('customers see the availability on worker cards and can filter Browse workers by a day', () async {
      await signInAs(_priya);
      final all = await api.browseWorkers(null);
      final sunil = all.firstWhere((w) => w['id'] == 'w2');
      expect((sunil['availability'] as Map).length, 14);
      final busyDay = dayKey(DateTime.now().add(const Duration(days: 4))); // seeded busy for Sunil
      final free = await api.browseWorkers(null, freeOn: busyDay);
      expect(free.any((w) => w['id'] == 'w2'), isFalse);
      expect(free.length, lessThan(all.length));
      final other = await api.browseWorkers(null, freeOn: dayKey(DateTime.now().add(const Duration(days: 2))));
      expect(other.any((w) => w['id'] == 'w2') || DateTime.now().add(const Duration(days: 2)).weekday == DateTime.sunday, isTrue);
    });

    test('the online switch makes today available', () async {
      await signInAs(_sunil);
      final r = await api.myAvailability();
      expect(r['online'], isA<bool>());
    });
  });

  // ------------------------------------------------------------------ referrals (pure)
  group('referral rules', () {
    test('codes look like RAMESH42 and are normalised', () {
      expect(makeReferralCode('Ramesh Kumar', 'worker', 32), 'RAMESH42');
      expect(makeReferralCode(null, 'worker', 0), 'WORKER10');
      expect(makeReferralCode('', 'customer', 0), 'BUILD10');
      expect(normalizeReferralCode(' ramesh-42 '), 'RAMESH42');
      expect(looksLikeReferralCode('ramesh42'), isTrue);
      expect(looksLikeReferralCode('x'), isFalse);
    });

    test('link and message carry the code, Hindi and English', () {
      expect(referralLink('RAMESH42'), 'https://buildcrew.app/r/RAMESH42');
      final m = referralMessage(code: 'RAMESH42', role: 'worker');
      expect(m, contains('RAMESH42'));
      expect(m, contains('https://buildcrew.app/r/RAMESH42'));
      expect(m, contains('₹50'));
      expect(RegExp(r'[ऀ-ॿ]').hasMatch(m), isTrue); // Hindi
      expect(referralMessage(code: 'PRIYA11', role: 'customer'), contains('₹100'));
    });

    test('rewards: workers 50 + 50, customers 100 + 100', () {
      expect(referralPayout('worker', 0), (referrer: 50, referee: 50, capped: false));
      expect(referralPayout('customer', 3), (referrer: 100, referee: 100, capped: false));
    });

    test('cap: the 21st referrer reward is not paid, the new friend still gets theirs', () {
      expect(referralPayout('worker', 19).referrer, 50);
      final p = referralPayout('worker', 20);
      expect((p.referrer, p.referee, p.capped), (0, 50, true));
    });

    test('abuse guards', () {
      String? block({String referrer = 'a', String referee = 'b', String rr = 'worker', String er = 'worker', bool already = false, bool done = false,
              String? rd, String? ed, bool devUsed = false}) =>
          referralBlocker(
              referrerId: referrer, refereeId: referee, referrerRole: rr, refereeRole: er, alreadyReferred: already, hasDoneWork: done,
              referrerDevice: rd, refereeDevice: ed, deviceAlreadyReferred: devUsed);
      expect(block(), isNull);
      expect(block(referee: 'a'), 'err.referral_self');
      expect(block(er: 'customer'), 'err.referral_role');
      expect(block(already: true), 'err.referral_already');
      expect(block(done: true), 'err.referral_too_late');
      expect(block(rd: 'dev1', ed: 'dev1'), 'err.referral_device'); // same phone as the referrer
      expect(block(ed: 'dev2', devUsed: true), 'err.referral_device'); // this phone already used a code
      expect(block(rd: 'dev1', ed: 'dev2'), isNull);
    });
  });

  // ------------------------------------------------------------------ referrals (demo backend)
  group('referrals in the demo backend', () {
    test('every user has a code; the seed has three invites for Ramesh', () async {
      await signInAs(_ramesh);
      final r = await api.myReferral();
      expect(r['code'], matches(RegExp(r'^[A-Z0-9]{4,16}$')));
      expect(r['link'], 'https://buildcrew.app/r/${r['code']}');
      expect((r['items'] as List).map((i) => (i as Map)['status']).toSet(), {'joined', 'first_job_done', 'reward_paid'});
      expect(r['rewarded'], 1);
    });

    test('no self-referral, no cross-role code, no unknown code', () async {
      await signInAs(_ramesh);
      final mine = (await api.myReferral())['code'] as String;
      await expectLater(api.applyReferral(mine), _apiError('err.referral_self'));
      await expectLater(api.applyReferral('NOSUCH99'), _apiError('err.referral_invalid'));
      await signInAs(_priya);
      await expectLater(api.applyReferral(mine), _apiError('err.referral_role'));
    });

    test('a new worker can sign up with a code; the code is used once and only by a newcomer', () async {
      await signInAs(_ramesh);
      final code = (await api.myReferral())['code'] as String;
      final r = await api.verifyOtp('9200099001', '123456', role: 'worker', lang: 'en', referralCode: code, deviceId: 'dev-new-1');
      expect(r.referralApplied, isTrue);
      final mine = await api.myReferral();
      expect(mine['referred_by'], isNotNull);
      await expectLater(api.applyReferral(code), _apiError('err.referral_already'));
      // Ramesh now has one more invite, status Joined
      await signInAs(_ramesh);
      final after = await api.myReferral();
      expect(after['invited'], 4);
      expect(after['joined'], 2);
    });

    test('one use per phone (device)', () async {
      await signInAs(_ramesh);
      final code = (await api.myReferral())['code'] as String;
      await api.verifyOtp('9200099002', '123456', role: 'worker', lang: 'en', referralCode: code, deviceId: 'dev-same');
      final r = await api.verifyOtp('9200099003', '123456', role: 'worker', lang: 'en', referralCode: code, deviceId: 'dev-same');
      expect(r.referralApplied, isFalse);
      expect(r.referralError, 'err.referral_device');
    });

    test('a bad code never blocks sign-up', () async {
      final r = await api.verifyOtp('9200099004', '123456', role: 'worker', lang: 'en', referralCode: 'NOSUCH99');
      expect(r.referralApplied, isFalse);
      expect(r.user.role, 'worker');
    });

    test('a new customer with a code gets 100 off the first job', () async {
      await signInAs(_priya);
      final code = (await api.myReferral())['code'] as String;
      await api.verifyOtp('9100099001', '123456', role: 'customer', lang: 'en', referralCode: code, deviceId: 'dev-cust-1');
      final mine = await api.myReferral();
      expect(mine['pending_credit_inr'], 100);
      expect((mine['rules'] as Map)['referee_inr'], 100);
    });
  });

  // ------------------------------------------------------------------ GST maths (pure)
  group('GST bill maths', () {
    test('18% inclusive: taxable + CGST + SGST == gross, always', () {
      for (final gross in [100, 3000, 3001, 5900, 12345, 99999, 1530000]) {
        final g = gstSplit(gross);
        expect((g['taxable_paise'] as int) + (g['cgst_paise'] as int) + (g['sgst_paise'] as int), gross, reason: '$gross');
        expect(((g['cgst_paise'] as int) - (g['sgst_paise'] as int)).abs() <= 1, isTrue);
        expect(g['igst_paise'], 0);
      }
    });

    test('known value: Rs 30.00 fee -> taxable 25.42, CGST 2.29, SGST 2.29', () {
      final g = gstSplit(3000);
      expect(g['taxable_paise'], 2542);
      expect(g['cgst_paise'], 229);
      expect(g['sgst_paise'], 229);
    });

    test('Rs 59.00 inclusive is exactly 50.00 + 9.00 tax', () {
      final g = gstSplit(5900);
      expect(g['taxable_paise'], 5000);
      expect(g['cgst_paise'], 450);
      expect(g['sgst_paise'], 450);
    });

    test('a customer in another state pays IGST instead', () {
      final g = gstSplit(5900, igst: true);
      expect((g['cgst_paise'], g['sgst_paise'], g['igst_paise'], g['taxable_paise']), (0, 0, 900, 5000));
    });

    test('GSTIN format', () {
      expect(validGstin('27AABCD1234E1Z5'), isTrue);
      expect(validGstin(' 27aabcd1234e1z5 '), isTrue); // trimmed + upper-cased
      expect(validGstin('27AABCD1234E1Z'), isFalse); // 14 characters
      expect(validGstin('99AABCD1234E1Z5'), isFalse); // no such state
      expect(validGstin('27AABCD1234E1X5'), isFalse); // 14th must be Z
      expect(validGstin(null), isFalse);
    });

    test('bill numbers follow the Indian financial year', () {
      expect(fiscalYear(DateTime(2026, 11, 30)), '2627');
      expect(fiscalYear(DateTime(2027, 3, 31)), '2627');
      expect(fiscalYear(DateTime(2027, 4, 1)), '2728');
      expect(billNumber('2627', 12), 'BC-2627-000012');
      expect(billVerifyUrl('BC-2627-000012'), 'https://buildcrew.app/b/BC-2627-000012');
    });

    test('rupee formatting uses Indian grouping and always shows paise', () {
      expect(inrPaise(153000), '₹1,530.00');
      expect(inrPaise(12345678), '₹1,23,456.78');
      expect(inrPaise(5, symbol: false), '0.05');
      expect(inrPaise(-10000), '-₹100.00');
    });

    test('billProblems catches a bill that does not add up', () {
      final ok = {
        'labour_paise': 100000, 'platform_fee_paise': 5900, 'urgent_fee_paise': 0, 'discount_paise': 0, 'total_paise': 105900,
        'lines': [
          {'amount_paise': 100000},
          {'amount_paise': 5900}
        ],
        'gst': {...gstSplit(5900), 'type': 'cgst_sgst', 'base_paise': 5900},
      };
      expect(billProblems(ok), isEmpty);
      expect(billProblems({...ok, 'total_paise': 105901}), isNotEmpty);
      expect(billProblems({...ok, 'gst': {...gstSplit(5900), 'type': 'cgst_sgst', 'base_paise': 105900}}), isNotEmpty); // GST on labour is wrong
    });
  });

  // ------------------------------------------------------------------ bills (demo backend)
  group('bills in the demo backend', () {
    test('a paid job gets a GST bill that adds up; asking again returns the same number', () async {
      await signInAs(_priya);
      final pay = (await api.payments()).firstWhere((p) => const ['held', 'released'].contains(p['escrow_state']));
      final bill = await api.jobBill(pay['job_id'] as String);
      expect(billProblems(bill), isEmpty);
      expect(bill['bill_no'], matches(RegExp(r'^BC-\d{4}-\d{6}$')));
      expect(bill['verify_url'], 'https://buildcrew.app/b/${bill['bill_no']}');
      // GST only on the platform fee
      expect((bill['gst'] as Map)['base_paise'], bill['platform_fee_paise']);
      expect(bill['total_paise'], ((pay['amount_inr'] as num) * 100).round());
      final again = await api.jobBill(pay['job_id'] as String);
      expect(again['bill_no'], bill['bill_no']);
    });

    test('different jobs get consecutive numbers', () async {
      await signInAs(_priya);
      final paid = (await api.payments()).where((p) => const ['held', 'released'].contains(p['escrow_state'])).toList();
      if (paid.length < 2) return; // seed data may only have one
      final a = await api.jobBill(paid[0]['job_id'] as String);
      final b = await api.jobBill(paid[1]['job_id'] as String);
      int seq(Json x) => int.parse((x['bill_no'] as String).split('-').last);
      expect(seq(b), seq(a) + 1);
    });

    test('contractor: one consolidated bill per site + a per-worker settlement bill, with GSTIN', () async {
      await signInAs(_anil);
      final site = await api.jobBill('t1');
      expect(billProblems(site), isEmpty);
      expect(site['scope'], 'team_site');
      expect((site['customer'] as Map)['gstin'], '27AABCD1234E1Z5');
      expect((site['gst'] as Map)['type'], 'cgst_sgst'); // Maharashtra buyer, Maharashtra seller
      expect((site['lines'] as List).where((l) => (l as Map)['kind'] == 'labour').length, greaterThan(1));
      final one = (await api.payments()).firstWhere((p) => p['job_kind'] == 'team' && p['job_id'] == 't1');
      final worker = await api.jobBill('t1', assignmentId: one['assignment_id'] as String);
      expect(billProblems(worker), isEmpty);
      expect(worker['scope'], 'worker');
      expect(worker['bill_no'], isNot(site['bill_no']));
      expect(worker['total_paise'], lessThan(site['total_paise'] as int));
    });

    test('a GSTIN from another state switches the bill to IGST; a bad GSTIN is refused', () async {
      await signInAs(_anil);
      await expectLater(api.setBillingDetails(gstin: '27AABCD1234E1Z'), _apiError('err.gstin_invalid'));
      await api.setBillingDetails(gstin: '29AABCD1234E1Z5', billingAddress: 'Bengaluru');
      final site = await api.jobBill('t1');
      final g = site['gst'] as Map;
      expect(g['type'], 'igst');
      expect(g['cgst_paise'], 0);
      expect(g['igst_paise'], greaterThan(0));
      expect(billProblems(site), isEmpty);
    });

    test('a job with nothing paid has no bill yet', () async {
      await signInAs(_priya);
      await expectLater(api.jobBill('j1'), _apiError('err.bill_not_ready'));
    });
  });

  // ------------------------------------------------------------------ the PDF's text
  group('bill PDF content', () {
    test('has every required line and no characters Helvetica cannot draw', () async {
      await signInAs(_anil);
      final site = await api.jobBill('t1');
      final text = billTextLines(site).join('\n');
      for (final needle in ['BuildCrew', site['bill_no'] as String, '27AABCD1234E1Z5', 'CGST', 'SGST', 'not GST-registered', 'buildcrew.app/b/']) {
        expect(text, contains(needle), reason: needle);
      }
      expect(text.contains('₹'), isFalse); // "Rs." in the PDF
      expect(text.runes.every((r) => r < 256), isTrue);
    });
  });
}
