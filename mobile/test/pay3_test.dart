import 'package:buildcrew/core/api.dart';
import 'package:buildcrew/core/demo_api.dart';
import 'package:buildcrew/core/feat2_logic.dart';
import 'package:buildcrew/core/money.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Payment v3 ("25% advance", homeowner jobs) + visit bonus: pure math (MoneyRules) and the same rules through DemoApi.
/// Mirror of backend/tests/test_payment_v3.py.
const _priya = '9100000001'; // customer with earlier bookings (no launch offer)
const _ramesh = '9200000001'; // mason (has a UPI ID in the seed)

late DemoApi api;

Future<SessionUser> signInAs(String phone) async {
  final r = await api.verifyOtp(phone, '123456', role: phone.startsWith('92') ? 'worker' : 'customer', lang: 'en');
  return r.user;
}

Matcher _apiError(String code) => throwsA(isA<ApiException>().having((e) => e.code, 'code', code));

String _day(int n) {
  final d = DateTime.now().add(Duration(days: n));
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

Json _body() => {
      'location_lat': 18.5074, 'location_lng': 73.8077, 'address_text': 'Plot 12, Kothrud, Pune', 'city': 'Pune', 'locality': 'Kothrud',
      'start_date': _day(2),
      'work_items': [
        {
          'trade': 'mason', 'description_language': 'en', 'photo_keys': ['p/a.jpg', 'p/b.jpg'], 'transcript': null, 'audio_key': null,
          'text_description': 'Compound wall 40 ft, 5 ft high, 9-inch brick, plaster not needed at all',
        }
      ],
    };

/// Priya posts, Ramesh quotes [price], Priya accepts + pays. Leaves Priya signed in.
Future<({String jobId, String aid, Json quote})> _hire(int price) async {
  await signInAs(_priya);
  final jobId = (await api.createJob(_body()))['id'] as String;
  await signInAs(_ramesh);
  await api.placeBid(jobId, price, 'p3-$jobId');
  await signInAs(_priya);
  final bid = ((await api.customerJob(jobId))['bids'] as List).cast<Json>().first;
  final aid = (await api.acceptBid(jobId, bid['id'] as String))['assignment_id'] as String;
  await api.payJob(jobId, 'upi');
  return (jobId: jobId, aid: aid, quote: bid);
}

/// Ramesh enters the start code and finishes; Priya confirms the work. Leaves Priya signed in.
Future<void> _finish(String jobId, String aid) async {
  final code = (((await api.customerJob(jobId))['assignment'] as Map)['start_code'] as Map)['code'] as String;
  await signInAs(_ramesh);
  await api.startWork(aid, code: code);
  await api.markDone(aid, photos: ['done.jpg']);
  await signInAs(_priya);
  await api.completeJob(jobId);
}

Future<Map> _bonus(String aid) async {
  await signInAs(_ramesh);
  final e = await api.earnings();
  await signInAs(_priya);
  return ((e['visit_bonus'] as Map)['jobs'] as List).cast<Map>().firstWhere((b) => true, orElse: () => {});
}

void main() {
  DemoApi.requireVoice = false;
  TestWidgetsFlutterBinding.ensureInitialized();

  group('pure math (MoneyRules v3)', () {
    test('owner example: P = Rs 100, fee Rs 30 -> 25 + 50 + 30 + 14.40 = Rs 119.40 now, Rs 75 later', () {
      final f = MoneyRules.compute(10000, city: 'Jalandhar', advancePct: 25);
      expect(f.isAdvance, isTrue);
      expect(f.advancePaise, 2500);
      expect(f.visitingFeePaise, 5000);
      expect(f.baseFeePaise, 3000);
      expect(f.feeGstPaise, 1440);
      expect(f.totalPaise, 11940);
      expect(f.balancePaise, 7500);
      expect(f.workerPayoutPaise, 2500);
      expect(f.feesPaise, 8000);
    });

    test('Govt GST on the FULL price, offer only on the platform fee, card on the pay-now amount, multi-day', () {
      final g = MoneyRules.compute(150000, city: 'Jalandhar', advancePct: 25, labourGst: true);
      expect(g.labourGstPaise, 27000);
      expect(g.totalPaise, 37500 + 27000 + 3000 + 5000 + 1440);
      final o = MoneyRules.compute(10000, city: 'Jalandhar', advancePct: 25, offerPaise: 5000, offerCode: 'first_booking');
      expect(o.offerPaise, 3000);
      expect(o.feeGstPaise, 900);
      expect(o.totalPaise, 2500 + 5000 + 900);
      final c = MoneyRules.compute(10000, city: 'Jalandhar', advancePct: 25, method: 'card');
      expect(c.cardChargePaise, 239);
      expect(c.totalPaise, 11940 + 239);
      final m = MoneyRules.compute(300000, days: 3, city: 'Jalandhar', advancePct: 25);
      expect(m.baseFeePaise, 4000);
      expect(m.advancePaise, 75000);
      expect(m.balancePaise, 225000);
      // team escrow (full scheme) is unchanged
      final t = MoneyRules.compute(240000, days: 3, city: 'Delhi');
      expect(t.isAdvance, isFalse);
      expect(t.visitingFeePaise, 0);
      expect(t.totalPaise, 240000 + 6000 + 1080);
    });

    test('rounding, UPI ID / reference checks, UPI link, IST month + pay date, bonus <= visiting fee', () {
      expect(MoneyRules.advanceOf(10200), 2600);
      expect(MoneyRules.advanceOf(10100), 2500);
      expect(MoneyRules.validVpa('ramesh.k@oksbi'), isTrue);
      expect(MoneyRules.validVpa('not-a-vpa'), isFalse);
      expect(MoneyRules.validUtr('412345678901'), isTrue);
      expect(MoneyRules.validUtr('12345'), isFalse);
      expect(MoneyRules.upiLink(vpa: 'r@okaxis', name: 'Ramesh Pawar', amountPaise: 7500, note: 'BuildCrew BCJ1'),
          'upi://pay?pa=r%40okaxis&pn=Ramesh%20Pawar&am=75.00&cu=INR&tn=BuildCrew%20BCJ1');
      expect(MoneyRules.monthOf(DateTime.utc(2026, 11, 30, 19)), '2026-12');
      expect(MoneyRules.monthOf(DateTime.utc(2026, 11, 30, 18)), '2026-11');
      expect(MoneyRules.bonusPayDate('2026-12'), DateTime(2027, 1, 1));
      expect(MoneyRules.visitBonus('Pune'), 3000);
      expect(MoneyRules.visitBonus('Pune') <= MoneyRules.visitingFee('Pune'), isTrue);
      expect(MoneyRules.balanceBlocked(2), isTrue);
      expect(MoneyRules.balanceBlocked(1), isFalse);
    });
  });

  group('DemoApi flows (v3)', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      api = DemoApi()..language = 'en';
    });

    test('quote split, pay now, pay later directly, Paisa mila releases the advance, bill note, visit bonus earned', () async {
      final h = await _hire(15000);
      expect(h.quote['split'], {'now_inr': 3844.4, 'later_inr': 11250, 'advance_inr': 3750, 'price_inr': 15000, 'advance_pct': 25});
      var a = (await api.customerJob(h.jobId))['assignment'] as Map;
      expect((a['payment'] as Map)['amount_inr'], 3844.4);
      expect((a['payment'] as Map)['scheme'], 'advance');
      await expectLater(api.markBalancePaid(h.jobId, method: 'upi'), _apiError('err.balance_not_due'));
      await _finish(h.jobId, h.aid);
      a = (await api.customerJob(h.jobId))['assignment'] as Map;
      final bal = a['balance'] as Map;
      expect(bal['state'], 'due');
      expect(bal['amount_inr'], 11250);
      expect(bal['worker_upi'], isNotNull, reason: 'shown to the hiring customer only');
      expect((await _bonus(h.aid))['status'], 'pending');
      expect((await api.markBalancePaid(h.jobId, method: 'cash'))['state'], 'marked');
      await signInAs(_ramesh);
      final mine = (await api.assignments()).firstWhere((x) => x['id'] == h.aid);
      expect((mine['balance'] as Map)['state'], 'marked');
      expect((mine['balance'] as Map).containsKey('worker_upi'), isFalse);
      final out = await api.confirmBalance(h.aid, true);
      expect(out['state'], 'confirmed');
      expect(out['advance_state'], 'released');
      final e = await api.earnings();
      expect(e['direct_received_inr'], 11250);
      expect((e['visit_bonus'] as Map)['this_month_inr'], 30);
      await signInAs(_priya);
      final bill = await api.jobBill(h.jobId);
      expect(billProblems(bill), isEmpty);
      expect(bill['total_paise'], 384440);
      expect([for (final l in bill['lines'] as List) (l as Map)['kind']], ['advance', 'platform_fee', 'visiting_fee', 'fee_gst']);
      expect((bill['direct_payment'] as Map)['state'], 'confirmed');
    });

    test('48 h auto-release after "paid"; Nahi mila opens a dispute; two open ones block new posts', () async {
      final h = await _hire(15000);
      await _finish(h.jobId, h.aid);
      await api.markBalancePaid(h.jobId, method: 'upi', utr: '412345678901');
      await api.demoSkipTime(h.jobId, const Duration(hours: 49));
      final a = (await api.customerJob(h.jobId))['assignment'] as Map;
      expect((a['balance'] as Map)['state'], 'auto');
      expect((a['payment'] as Map)['escrow_state'], 'released');

      for (var i = 0; i < 2; i++) {
        final x = await _hire(15000);
        await _finish(x.jobId, x.aid);
        await signInAs(_ramesh);
        final r = await api.confirmBalance(x.aid, false);
        expect(r['state'], 'not_paid');
        expect(r['advance_state'], 'held');
        await signInAs(_priya);
      }
      await expectLater(api.createJob(_body()), _apiError('err.balance_unpaid_block'));
    });

    test('cancel after arrival: advance back, fees kept, visit bonus earned; worker withdraws: bonus forfeited', () async {
      final h = await _hire(15000);
      final code = (((await api.customerJob(h.jobId))['assignment'] as Map)['start_code'] as Map)['code'] as String;
      await signInAs(_ramesh);
      await api.startWork(h.aid, code: code);
      await signInAs(_priya);
      final out = await api.cancelJob(h.jobId);
      expect(out['refunded_inr'], 3750);
      expect(out['kept_inr'], 94.4);
      expect((await _bonus(h.aid))['status'], 'earned');

      final w = await _hire(15000);
      await signInAs(_ramesh);
      expect((await api.withdrawHire(w.aid))['refunded_inr'], 3844.4);
      final e = await api.earnings();
      final rows = ((e['visit_bonus'] as Map)['jobs'] as List).cast<Map>();
      expect(rows.any((b) => b['status'] == 'forfeited' && b['reason'] == 'worker_cancelled'), isTrue);
    });

    test('worker UPI ID is validated before it is saved', () async {
      await signInAs(_ramesh);
      await expectLater(api.setWorkerUpi('nope'), _apiError('err.upi_vpa_invalid'));
      expect((await api.setWorkerUpi(' Ramesh.P@OKSBI '))['upi_id'], 'ramesh.p@oksbi');
      expect((await api.workerProfile())['upi_id'], 'ramesh.p@oksbi');
    });
  });
}
