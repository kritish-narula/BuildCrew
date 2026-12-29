import 'package:buildcrew/core/api.dart';
import 'package:buildcrew/core/demo_api.dart';
import 'package:buildcrew/core/feat2_logic.dart';
import 'package:buildcrew/core/money.dart';
import 'package:buildcrew/core/theme.dart';
import 'package:buildcrew/l10n/gen/app_localizations.dart';
import 'package:buildcrew/widgets/money_widgets.dart';
import 'package:buildcrew/widgets/pay3_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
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

Widget _app(Widget home) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      locale: const Locale('en'),
      supportedLocales: L.supportedLocales,
      localizationsDelegates: const [L.delegate, GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      home: Scaffold(body: ListView(padding: const EdgeInsets.all(16), children: [home])),
    );

/// The visit bonus row of one job (worker earnings), by job id. Leaves Priya signed in.
Future<Map> _bonusJob(String jobId) async {
  await signInAs(_ramesh);
  final e = await api.earnings();
  await signInAs(_priya);
  return ((e['visit_bonus'] as Map)['jobs'] as List).cast<Map>().firstWhere((b) => b['job_id'] == jobId, orElse: () => {});
}

void main() {
  DemoApi.requireVoice = false;
  TestWidgetsFlutterBinding.ensureInitialized();

  group('pure math (MoneyRules v3)', () {
    test('owner example: P = Rs 100, fee Rs 30 -> 25 + 20 + 30 + 9 = Rs 84 now, Rs 75 later', () {
      final f = MoneyRules.compute(10000, city: 'Jalandhar', advancePct: 25);
      expect(f.isAdvance, isTrue);
      expect(f.advancePaise, 2500);
      expect(f.visitingFeePaise, 2000);
      expect(f.baseFeePaise, 3000);
      expect(f.feeGstPaise, 900);
      expect(f.totalPaise, 8400);
      expect(f.balancePaise, 7500);
      expect(f.workerPayoutPaise, 2500);
      expect(f.feesPaise, 5000);
    });

    test('flagged trade, P = Rs 100: + Govt GST on work 5% = Rs 5 -> Rs 89 now', () {
      final bp = MoneyRules.labourGstBp(['plumber']);
      expect(bp, 500);
      final f = MoneyRules.compute(10000, city: 'Jalandhar', advancePct: 25, labourGstBp: bp);
      expect(f.labourGstPaise, 500);
      expect(f.labourGstBp, 500);
      expect(f.totalPaise, 8900);
      expect(f.balancePaise, 7500);
    });

    test('Govt GST on the FULL price, offer only on the platform fee, card on the pay-now amount, multi-day', () {
      final g = MoneyRules.compute(150000, city: 'Jalandhar', advancePct: 25, labourGst: true);
      expect(g.labourGstPaise, 7500); // 5% of the full Rs 1,500
      expect(g.totalPaise, 37500 + 7500 + 3000 + 2000 + 900);
      final o = MoneyRules.compute(10000, city: 'Jalandhar', advancePct: 25, offerPaise: 5000, offerCode: 'first_booking');
      expect(o.offerPaise, 3000);
      expect(o.feeGstPaise, 360);
      expect(o.totalPaise, 2500 + 2000 + 360);
      final c = MoneyRules.compute(10000, city: 'Jalandhar', advancePct: 25, method: 'card');
      expect(c.cardChargePaise, 168);
      expect(c.totalPaise, 8400 + 168);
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
      expect(MoneyRules.visitBonus('Pune'), 2000);
      expect(MoneyRules.visitingFee('Pune'), 2000);
      for (final c in ['Delhi', 'Jalandhar', 'Noida', 'Gurugram']) {
        expect(MoneyRules.visitingFee(c), 2000);
        expect(MoneyRules.visitBonus(c), 2000);
      }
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
      expect(h.quote['split'], {'now_inr': 3809, 'later_inr': 11250, 'advance_inr': 3750, 'price_inr': 15000, 'advance_pct': 25});
      var a = (await api.customerJob(h.jobId))['assignment'] as Map;
      expect((a['payment'] as Map)['amount_inr'], 3809); // 3750 + 20 visiting + 30 fee + 9 GST (18% of 50)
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
      var e = await api.earnings();
      expect(e['direct_received_inr'], 11250);
      // earned, but the amount waits for the customer's rating: "up to Rs 20"
      expect((e['visit_bonus'] as Map)['this_month_inr'], 0);
      expect((e['visit_bonus'] as Map)['awaiting_rating_jobs'], 1);
      expect((e['visit_bonus'] as Map)['awaiting_rating_up_to_inr'], 20);
      await signInAs(_priya);
      await api.rateWorker(h.jobId, {'quality': 4, 'timeliness': 4, 'behaviour': 4, 'value_for_money': 4});
      await signInAs(_ramesh);
      e = await api.earnings();
      expect((e['visit_bonus'] as Map)['this_month_inr'], 16); // 4 stars -> Rs 16 of Rs 20
      final row = ((e['visit_bonus'] as Map)['jobs'] as List).cast<Map>().first;
      expect([row['stars'], row['amount_inr'], row['max_inr'], row['basis'], row['rated']], [4.0, 16, 20, 'rating', true]);
      await signInAs(_priya);
      final bill = await api.jobBill(h.jobId);
      expect(billProblems(bill), isEmpty);
      expect(bill['total_paise'], 380900);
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
      expect(out['kept_inr'], 59);
      final cb = await _bonus(h.aid);
      expect([cb['status'], cb['basis'], cb['amount_inr']], ['earned', 'cancel', 20]); // he travelled: the full Rs 20

      final w = await _hire(15000);
      await signInAs(_ramesh);
      expect((await api.withdrawHire(w.aid))['refunded_inr'], 3809);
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

  group('v1.1.1: Govt GST on work 5% + visit bonus by rating', () {
    test('labour GST 5%: 2.5% CGST + 2.5% SGST, or 5% IGST; fees stay 18%; labels', () {
      final f = MoneyRules.compute(150000, advancePct: 25, labourGstBp: MoneyRules.labourGstBp(['carpenter']));
      expect(f.labourGstPaise, 7500);
      expect(MoneyRules.gstLines(7500), {'cgst_paise': 3750, 'sgst_paise': 3750, 'igst_paise': 0});
      expect(MoneyRules.gstLines(7500, igst: true), {'cgst_paise': 0, 'sgst_paise': 0, 'igst_paise': 7500});
      expect(f.feeGstPaise, MoneyRules.pctOf(3000 + 2000, 18));
      expect(MoneyRules.labourGstBp(['plumber'], workerHasGstin: true), 0);
      expect(MoneyRules.labourGstBp(['mason', 'painter']), 0);
      expect(MoneyRules.rateLabel(500), '5');
      expect(MoneyRules.rateLabel(250), '2.5');
      expect(MoneyRules.rateLabel(1800), '18');
      expect(MoneyRules.labourGstRateOf({'labour_gst_pct': 5, 'labour_gst_inr': 75, 'labour_inr': 1500}), '5');
      expect(MoneyRules.labourGstRateOf({'labour_gst_inr': 270, 'labour_inr': 1500}), '18'); // older answer: derived
      expect(pctLabel(2.5), '2.5');
      expect(labourGstPct({'rate_bp': 500, 'rate_pct': 5.0}), 5);
    });

    test('bonus = max x stars / 5 in paise, rounded half up', () {
      expect([for (final s in [5, 4.5, 4, 3, 2, 1, 0]) MoneyRules.bonusByStars(2000, s)], [2000, 1800, 1600, 1200, 800, 400, 0]);
      expect(MoneyRules.bonusByStars(2000, 4.25), 1700);
      expect(MoneyRules.bonusByStars(1999, 3), 1199);
      expect(MoneyRules.bonusByStars(2001, 2.5), 1001);
      expect(MoneyRules.bonusByStars(2000, 9), 2000);
    });

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      api = DemoApi()..language = 'en';
    });

    Future<({String jobId, String aid})> paidAndConfirmed() async {
      final h = await _hire(15000);
      await _finish(h.jobId, h.aid);
      await api.markBalancePaid(h.jobId, method: 'cash');
      await signInAs(_ramesh);
      await api.confirmBalance(h.aid, true);
      await signInAs(_priya);
      return (jobId: h.jobId, aid: h.aid);
    }

    test('5, 3 and mixed stars; unrated is "up to" and is not paid', () async {
      final a = await paidAndConfirmed();
      var b = await _bonusJob(a.jobId);
      expect([b['status'], b['rated'], b['basis'], b['max_inr']], ['earned', false, null, 20]);
      await api.rateWorker(a.jobId, {'quality': 5, 'timeliness': 5, 'behaviour': 5, 'value_for_money': 5});
      b = await _bonusJob(a.jobId);
      expect([b['amount_inr'], b['stars']], [20, 5.0]);
      final c = await paidAndConfirmed();
      await api.rateWorker(c.jobId, {'quality': 3, 'timeliness': 3, 'behaviour': 3, 'value_for_money': 3});
      expect((await _bonusJob(c.jobId))['amount_inr'], 12);
      final m = await paidAndConfirmed();
      await api.rateWorker(m.jobId, {'quality': 5, 'timeliness': 4, 'behaviour': 5, 'value_for_money': 4});
      expect((await _bonusJob(m.jobId))['amount_inr'], 18); // 4.5 stars
    });

    test('never rated: 48 h later the auto-rating gives the full Rs 20; a later real rating replaces it', () async {
      final a = await paidAndConfirmed();
      await api.demoSkipTime(a.jobId, const Duration(hours: 49));
      var b = await _bonusJob(a.jobId);
      expect([b['basis'], b['amount_inr'], b['rated']], ['auto', 20, true]);
      await api.rateWorker(a.jobId, {'quality': 2, 'timeliness': 2, 'behaviour': 2, 'value_for_money': 2});
      b = await _bonusJob(a.jobId);
      expect([b['basis'], b['amount_inr']], ['rating', 8]);
    });

    test('a re-fix forfeits a rated bonus', () async {
      final a = await paidAndConfirmed();
      await api.rateWorker(a.jobId, {'quality': 5, 'timeliness': 5, 'behaviour': 5, 'value_for_money': 5});
      expect((await _bonusJob(a.jobId))['status'], 'earned');
      await api.requestRefix(a.jobId, reason: 'The wall cracked again', photos: ['crack.jpg']);
      final b = await _bonusJob(a.jobId);
      expect([b['status'], b['reason']], ['forfeited', 'refix']);
    });
  });

  group('v1.1.1 widgets', () {
    testWidgets('visit bonus card: stars and amount per job, up to Rs 20 while unrated, get 5 stars line', (t) async {
      await t.pumpWidget(_app(const VisitBonusCard(bonus: {
        'month': '2026-12', 'pay_on': '2027-01-01', 'this_month_inr': 16, 'this_month_jobs': 1, 'pending_inr': 20, 'pending_jobs': 1,
        'awaiting_rating_jobs': 0, 'max_per_job_inr': 20,
        'jobs': [
          {'id': 'a', 'locality': 'Kothrud', 'customer_name': 'Priya', 'amount_inr': 16, 'max_inr': 20, 'stars': 4.0, 'basis': 'rating',
            'rated': true, 'status': 'earned', 'date': '2026-12-20'},
          {'id': 'b', 'locality': 'Baner', 'customer_name': 'Neha', 'amount_inr': 20, 'max_inr': 20, 'stars': null, 'basis': null,
            'rated': false, 'status': 'pending', 'date': '2026-12-22'},
          {'id': 'c', 'locality': 'Pimpri', 'customer_name': 'Kiran', 'amount_inr': 20, 'max_inr': 20, 'stars': null, 'basis': 'cancel',
            'rated': true, 'status': 'earned', 'date': '2026-12-15'},
        ],
        'payouts': [],
      })));
      await t.pump();
      expect(find.text('4★ → ₹16 of ₹20'), findsOneWidget);
      expect(find.text('Get 5★ to earn the full ₹20 visit bonus'), findsOneWidget);
      expect(find.text('Waiting for rating · up to ₹20'), findsOneWidget);
      expect(find.text('up to ₹20'), findsOneWidget);
      expect(find.text('You came, customer cancelled → full ₹20'), findsOneWidget);
    });

    testWidgets('worker split banner: "+ up to Rs 20" before the rating, "4 stars -> Rs 16 of Rs 20" after', (t) async {
      await t.pumpWidget(_app(const Column(children: [
        WorkerSplitBanner(price: 100, visitBonus: 20),
        WorkerSplitBanner(price: 100, visitBonus: 16, bonusStars: 4, bonusMax: 20),
      ])));
      await t.pump();
      expect(find.text('+ up to ₹20 visit bonus (depends on your rating)'), findsOneWidget);
      expect(find.text('Visit bonus: 4★ → ₹16 of ₹20'), findsOneWidget);
    });

    testWidgets('payment lines say "Govt GST on work (5%)", fees stay "GST 18% on fees"', (t) async {
      await t.pumpWidget(_app(Builder(builder: (c) => Column(children: feeLines(L.of(c), const {
        'scheme': 'advance', 'advance_pct': 25, 'labour_inr': 100, 'advance_inr': 25, 'visiting_fee_inr': 20, 'base_fee_inr': 30,
        'fee_gst_inr': 9, 'labour_gst_inr': 5, 'labour_gst_pct': 5, 'amount_inr': 89,
      }, card: false)))));
      await t.pump();
      expect(find.textContaining('Govt GST on work (5%)'), findsOneWidget);
      expect(find.textContaining('18%'), findsOneWidget);
      expect(find.textContaining('(18%)'), findsNothing);
    });
  });
}
