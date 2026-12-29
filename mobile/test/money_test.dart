import 'package:buildcrew/core/api.dart';
import 'package:buildcrew/core/demo_api.dart';
import 'package:buildcrew/core/feat2_logic.dart';
import 'package:buildcrew/core/money.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Money v2 (mirror of backend/tests/test_money.py): pure fee math + the same rules through the on-device DemoApi.
const _priya = '9100000001'; // customer c1 (has earlier bookings)
const _imran = '9200000003'; // plumber w3
const _venkat = '9200000005'; // electrician w5
const _santosh = '9200000023'; // helper
const _sunita = '9200000024'; // helper

late DemoApi api;

Future<SessionUser> signInAs(String phone, {String? role, String? device}) async {
  final r = await api.verifyOtp(phone, '123456', role: role ?? (phone.startsWith('92') ? 'worker' : 'customer'), lang: 'en', deviceId: device);
  return r.user;
}

Matcher _apiError(String code) => throwsA(isA<ApiException>().having((e) => e.code, 'code', code));

String _day(int n) {
  final d = DateTime.now().add(Duration(days: n));
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

Json _body({String trade = 'electrician', String city = 'Delhi', String? kind, int days = 3, int wage = 1000, int headcount = 2}) => {
      'location_lat': 28.6139,
      'location_lng': 77.2090,
      'address_text': 'H-12 Lajpat Nagar',
      'city': city,
      'locality': 'Lajpat Nagar',
      'start_date': _day(kind == 'team' ? 0 : 1),
      'scheduled_for': DateTime.now().add(const Duration(days: 1)).toUtc().toIso8601String(),
      'time_slot': 'exact',
      if (kind != null) 'kind': kind,
      'work_items': [
        {
          'trade': trade,
          'description_language': 'en',
          'text_description': 'Work needs doing properly; material is on site and water and power are available all day.',
          'photo_keys': ['photos/a.jpg', 'photos/b.jpg'],
          'transcript': null,
          'audio_key': null,
          if (kind == 'team') ...{'headcount': headcount, 'days': days, 'daily_wage_inr': wage},
        }
      ],
    };

/// [worker] quotes [price] on [jobId]; then [customer] accepts it. Returns the accept answer.
Future<Json> _hire(String jobId, String worker, num price, String customer) async {
  final w = await signInAs(worker);
  await api.placeBid(jobId, price.toInt(), 'ref-$jobId-$worker');
  await signInAs(customer);
  final bids = ((await api.customerJob(jobId))['bids'] as List).cast<Json>();
  final bid = bids.firstWhere((b) => (b['worker'] as Map)['id'] == w.id);
  return api.acceptBid(jobId, bid['id'] as String);
}

void main() {
  DemoApi.requireVoice = false;
  TestWidgetsFlutterBinding.ensureInitialized();

  group('pure fee math (MoneyRules)', () {
    test('per worker + per extra day, city rows, GST on top, worker keeps 100%', () {
      expect(MoneyRules.cityKey('New Delhi'), 'delhi');
      expect(MoneyRules.cityKey(' Gurugram '), 'gurgaon');
      expect(MoneyRules.cityKey('Greater Noida'), 'noida');
      expect(MoneyRules.cityKey('Pune'), 'default');
      expect(MoneyRules.baseFee(1, 'Pune'), 3000);
      expect(MoneyRules.baseFee(4, 'Pune'), 3000 + 3 * 500);
      expect(MoneyRules.baseFee(3, 'Faridabad'), 5000 + 2 * 500);
      final f = MoneyRules.compute(80000, days: 3, city: 'Delhi');
      expect(f.baseFeePaise, 6000);
      expect(f.feeGstPaise, 1080);
      expect(f.totalPaise, 80000 + 6000 + 1080);
      expect(f.workerPayoutPaise, 80000);
    });

    test('Govt GST on work only for flagged trades without a GSTIN; card adds 2%; offers are capped at the fee', () {
      expect(MoneyRules.gstOnLabour(['plumber']), isTrue);
      expect(MoneyRules.gstOnLabour(['carpenter']), isTrue);
      expect(MoneyRules.gstOnLabour(['plumber'], workerHasGstin: true), isFalse);
      expect(MoneyRules.gstOnLabour(['mason', 'painter']), isFalse);
      final g = MoneyRules.compute(100000, labourGst: true, method: 'card');
      expect(g.labourGstPaise, 5000); // 5% (CGST s.9(5)), not 18%
      expect(g.labourGstBp, 500);
      expect(g.subtotalPaise, 100000 + 5000 + 3000 + 540);
      expect(g.cardChargePaise, (g.subtotalPaise * 200 + 5000) ~/ 10000);
      final o = MoneyRules.compute(50000, city: 'Delhi', offerPaise: 9999, offerCode: 'first_booking');
      expect(o.offerPaise, 5000);
      expect(o.feeGstPaise, 0);
      expect(o.totalPaise, 50000);
      expect(MoneyRules.compute(50000, offerPaise: 0, offerCode: 'first_booking').offerCode, isNull);
    });

    test('best offer: trial > first > second on ties, never above the fee; referral only when larger', () {
      expect(MoneyRules.bestOffer(6000, trial: true, firstLeftPaise: 5000), ('contractor_trial', 6000));
      expect(MoneyRules.bestOffer(3000, firstLeftPaise: 5000, secondLeftPaise: 2500), ('first_booking', 3000));
      expect(MoneyRules.bestOffer(3000, secondLeftPaise: 2500), ('second_booking', 2500));
      expect(MoneyRules.bestOffer(3000), (null, 0));
      expect(MoneyRules.useReferral(10000, 5000), isTrue);
      expect(MoneyRules.useReferral(2000, 5000), isFalse);
    });

    test('GST halves never drift a paisa; day fee rules', () {
      for (var t = 0; t < 2000; t += 7) {
        final x = MoneyRules.gstLines(t);
        expect(x['cgst_paise']! + x['sgst_paise']!, t);
        expect((x['cgst_paise']! - x['sgst_paise']!).abs() <= 1, isTrue);
      }
      expect(MoneyRules.gstLines(900, igst: true)['igst_paise'], 900);
      expect(MoneyRules.dayFeeDue(workedDays: {}, day: '2026-12-07', daysPlanned: 3, alreadyCharged: false), isFalse); // first day = hire fee
      expect(MoneyRules.dayFeeDue(workedDays: {'2026-12-06'}, day: '2026-12-07', daysPlanned: 3, alreadyCharged: false), isTrue);
      expect(MoneyRules.dayFeeDue(workedDays: {'2026-12-06'}, day: '2026-12-06', daysPlanned: 3, alreadyCharged: false), isFalse);
      expect(MoneyRules.dayFeeDue(workedDays: {'a', 'b', 'c'}, day: 'd', daysPlanned: 3, alreadyCharged: false), isFalse);
      expect(MoneyRules.cashBlocked(3), isTrue);
      expect(MoneyRules.minWagePerDay('mason', 'Delhi'), 862);
      expect(MoneyRules.minWagePerDay('helper', 'Gurugram'), 585);
      expect(MoneyRules.minWagePerDay('mason', 'Pune'), 954);
    });
  });

  group('DemoApi money flows', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      api = DemoApi()..language = 'en';
    });

    test('first booking waives the Delhi fee; card shows and charges 2%; bill adds up', () async {
      await signInAs('9876500001', device: 'dev-money-1');
      expect((await api.customerOffers())['first_booking'], isTrue);
      final jobId = (await api.createJob(_body()))['id'] as String;
      expect((await api.customerJob(jobId))['offer_preview'], {'code': 'first_booking', 'amount_inr': 50});
      final acc = await _hire(jobId, _venkat, 1000, '9876500001');
      final p = acc['payment'] as Json;
      expect(p['offer_code'], 'first_booking');
      expect(p['offer_discount_inr'], 50);
      expect(p['fee_gst_inr'], 3.6); // v3: GST only on the Rs 20 visiting fee (offers never touch it)
      expect(p['amount_inr'], 273.6);
      expect(p['card_charge_if_card_inr'], 5.47); // 2% of the pay-now amount only
      final paid = await api.payJob(jobId, 'card');
      expect(paid['card_charge_inr'], 5.47);
      expect(paid['amount_inr'], 279.07);
      expect((await api.customerOffers())['first_booking'], isFalse);
      final bill = await api.jobBill(jobId);
      expect(billProblems(bill), isEmpty);
      expect([for (final l in bill['lines'] as List) (l as Map)['kind']], ['advance', 'platform_fee', 'offer', 'visiting_fee', 'fee_gst', 'card_charge']);
      expect((bill['direct_payment'] as Map)['amount_paise'], 75000);
      expect((bill['gst'] as Map)['type'], 'igst'); // Delhi site, platform state 27
    });

    test('plumber: Govt GST on work, unless the worker has a GSTIN', () async {
      await signInAs(_priya);
      final j1 = (await api.createJob(_body(trade: 'plumber', city: 'Pune')))['id'] as String;
      final p = (await _hire(j1, _imran, 1500, _priya))['payment'] as Json;
      expect(p['labour_gst_inr'], 75); // 5% of the full Rs 1,500
      expect(p['labour_gst_pct'], 5);
      final fee = (p['base_fee_inr'] as num) - (p['offer_discount_inr'] as num);
      // v3: GST on platform fee + visiting fee; Govt GST on work on the FULL price; only the 25% advance via BuildCrew
      expect(p['fee_gst_inr'], MoneyRules.inr(MoneyRules.pctOf(MoneyRules.paise(fee) + 2000, 18)));
      expect(p['amount_inr'], MoneyRules.inr(37500 + 7500 + MoneyRules.paise(fee) + 2000 + MoneyRules.paise(p['fee_gst_inr'] as num)));
      expect(p['worker_payout_inr'], 375);
      await api.payJob(j1, 'upi');
      final bill = await api.jobBill(j1);
      expect(billProblems(bill), isEmpty);
      final lab = (bill['lines'] as List).cast<Map>().firstWhere((l) => l['kind'] == 'labour_gst');
      expect(lab['description'], 'Govt GST on work (5%)');
      final lg = (bill['gst'] as Map)['labour_gst'] as Map; // Pune site = platform state: 2.5% CGST + 2.5% SGST
      expect([lg['cgst_paise'], lg['sgst_paise'], lg['igst_paise'], lg['rate_bp']], [3750, 3750, 0, 500]);

      await signInAs(_imran);
      await expectLater(api.setWorkerGstin('07AAACG2115R1Z'), _apiError('err.gstin_invalid'));
      expect((await api.setWorkerGstin(' 07aaacg2115r1zn '))['gstin'], '07AAACG2115R1ZN');
      expect((await api.workerProfile())['gstin'], '07AAACG2115R1ZN');
      await signInAs(_priya);
      final j2 = (await api.createJob(_body(trade: 'plumber', city: 'Pune')))['id'] as String;
      expect(((await _hire(j2, _imran, 1500, _priya))['payment'] as Json)['labour_gst_inr'], 0);
    });

    test('contractor: trial, cash wages, fee wallet, daily fee, Paisa mila / Nahi mila, block after 3', () async {
      const boss = '9876500050';
      final santoshId = (await signInAs(_santosh)).id;
      await signInAs(boss, role: 'contractor', device: 'dev-money-boss');
      final jobId = (await api.createJob(_body(kind: 'team', trade: 'helper', city: 'Pune', days: 3, wage: 900)))['id'] as String;
      expect((await api.setWageMode(jobId, 'cash'))['wage_mode'], 'cash');
      // first team hire: contractor trial, the hire fee is waived
      await _hire(jobId, _sunita, 900, boss);
      var w = await api.feeWallet();
      expect(w['balance_inr'], 0);
      expect(((w['items'] as List).first as Map)['offer_code'], 'contractor_trial');
      // 8 days later the trial is over: the next hire needs the wallet
      await api.demoSkipTime(jobId, const Duration(days: 8));
      await expectLater(_hire(jobId, _santosh, 900, boss), _apiError('err.wallet_low'));
      await expectLater(api.topupWallet(50), _apiError('err.wallet_topup_range'));
      expect((await api.topupWallet(500))['balance_inr'], 500);
      final bids = ((await api.customerJob(jobId))['bids'] as List).cast<Json>().where((b) => b['status'] == 'pending').toList();
      await api.acceptBid(jobId, bids.first['id'] as String);
      w = await api.feeWallet();
      expect(w['balance_inr'], MoneyRules.inr(50000 - 3540)); // Rs 30 hire fee + 18% GST
      final ros = await api.teamRoster(jobId);
      expect(ros['wage_mode'], 'cash');
      final row = (ros['workers'] as List).cast<Json>().firstWhere((r) => (r['worker'] as Map)['id'] == santoshId);
      expect(row['payment'], isNull);
      expect(row['cash'], isTrue);
      final aid = row['assignment_id'] as String;

      Future<void> checkIn() async {
        await signInAs(boss);
        final r = ((await api.teamRoster(jobId))['workers'] as List).cast<Json>().firstWhere((x) => x['assignment_id'] == aid);
        final code = (r['start_code'] as Map)['code'] as String;
        await signInAs(_santosh);
        await api.attendance({'assignment_id': aid, 'kind': 'in', 'lat': 28.6139, 'lng': 77.2090, 'start_code': code, 'client_ref': 'ci-${DateTime.now().microsecondsSinceEpoch}'});
      }

      await checkIn(); // day 1: covered by the hire fee
      await signInAs(boss);
      expect((await api.feeWallet())['balance_inr'], MoneyRules.inr(46460));
      await api.demoSkipTime(jobId, const Duration(days: 1));
      await checkIn(); // day 2: Rs 5 + 18% GST
      await signInAs(boss);
      expect((await api.feeWallet())['balance_inr'], MoneyRules.inr(46460 - 590));
      await api.demoSkipTime(jobId, const Duration(days: 1));
      await checkIn(); // day 3
      await signInAs(boss);
      expect((await api.feeWallet())['balance_inr'], MoneyRules.inr(46460 - 590 - 590));

      // the worker answers "Did you get paid Rs 900?" per worked day
      await signInAs(_santosh);
      final mine = (await api.assignments()).firstWhere((a) => a['id'] == aid);
      expect(mine['cash_payment'], isTrue);
      final days = [for (final c in mine['wage_confirms'] as List) (c as Map)['day'] as String];
      expect(days.length, 3);
      expect((await api.wageConfirm(aid, days[0], false))['status'], 'not_paid');
      expect(((await api.workerJob(jobId))['customer_summary'] as Map)['unpaid_reports'], 1);
      expect((await api.wageConfirm(aid, days[0], true))['status'], 'paid'); // "Paisa mila" later closes the complaint
      expect(((await api.workerJob(jobId))['customer_summary'] as Map)['unpaid_reports'], 0);
      for (final day in days) {
        await api.wageConfirm(aid, day, false);
      }
      expect(((await api.workerJob(jobId))['customer_summary'] as Map)['unpaid_reports'], 3);
      // three open "Nahi mila": no more cash hiring for this contractor
      await signInAs(boss);
      final job2 = (await api.createJob(_body(kind: 'team', trade: 'helper', city: 'Pune', days: 1, wage: 900)))['id'] as String;
      await expectLater(api.setWageMode(job2, 'cash'), _apiError('err.cash_blocked'));
    });
  });
}
