import 'package:buildcrew/core/api.dart';
import 'package:buildcrew/core/demo_api.dart';
import 'package:buildcrew/features/customer/job_templates.dart';
import 'package:buildcrew/widgets/feat1_widgets.dart' show estimateText;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// feat1 against the on-device demo backend: instant price estimate, urgent same-day jobs, customer reliability score.
/// Same persona switching as flow_test.dart (one DemoApi, `verifyOtp` changes who is signed in).
const _priya = '9100000001'; // customer c1: 14 earlier ratings, 4.8 stars, always pays quickly
const _neha = '9100000003'; // customer c3: cancelled her last 3 hires (seed), owns j2 (electrician / painter / helper)
const _anil = '9100000002'; // contractor
const _ramesh = '9200000001'; // mason w1, Kothrud, online
const _ramkumar = '9200000011'; // mason w11, Kothrud
const _venkat = '9200000005'; // electrician w5
const _selvam = '9200000009'; // painter w9: finished j5 for Neha

late DemoApi api;

Future<SessionUser> signInAs(String phone) async {
  final r = await api.verifyOtp(phone, '123456', role: phone.startsWith('91') ? 'customer' : 'worker', lang: 'en');
  return r.user;
}

Matcher _apiError(String code) => throwsA(isA<ApiException>().having((e) => e.code, 'code', code));

String _day(int n) {
  final d = DateTime.now().add(Duration(days: n));
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

Json _body({String trade = 'mason', String text = 'Compound wall 40 ft, 5 ft high, 9-inch brick, plaster not needed', bool urgent = false, String? direct, String? kind}) => {
      'location_lat': 18.5074,
      'location_lng': 73.8077,
      'address_text': 'Plot 12, Kothrud, Pune',
      'city': 'Pune',
      'locality': 'Kothrud',
      'start_date': _day(1),
      'scheduled_for': DateTime.now().add(const Duration(days: 1)).toUtc().toIso8601String(),
      'time_slot': 'exact',
      if (urgent) 'urgent': true,
      if (direct != null) 'direct_worker_id': direct,
      if (kind != null) 'kind': kind,
      'work_items': [
        {
          'trade': trade,
          'description_language': 'en',
          'text_description': text,
          'photo_keys': ['photos/wall_1.jpg', 'photos/wall_2.jpg'],
          'transcript': null,
          'audio_key': null,
          if (kind == 'team') ...{'headcount': 2, 'days': 3, 'daily_wage_inr': 1000},
        }
      ],
    };

/// The customer posts an urgent mason job; returns its id. Leaves the customer signed in.
Future<String> _urgentJob({String customer = _priya}) async {
  await signInAs(customer);
  return (await api.createJob(_body(urgent: true)))['id'] as String;
}

void main() {
  DemoApi.requireVoice = false; // these suites post many jobs without recording; the rule has its own test
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = DemoApi()..language = 'en';
  });

  group('instant price estimate', () {
    test('the range grows with the size of the work and stays ordered', () async {
      await signInAs(_priya);
      final small = await api.priceEstimate(['painter'], null, texts: ['Wall painting, 350 sq ft'], city: 'Pune');
      final big = await api.priceEstimate(['painter'], null, texts: ['Paint 3 rooms, 1050 sq ft'], city: 'Pune');
      expect(((small['items'] as List).first as Map)['basis'], '350 sq ft');
      expect(small['total_low_inr'] as num, lessThan(small['total_median_inr'] as num));
      expect(small['total_median_inr'] as num, lessThan(small['total_high_inr'] as num));
      expect(big['total_median_inr'] as num, greaterThan(2 * (small['total_median_inr'] as num)));
      expect(small['urgent_fee_inr'], 49);
    });

    test('one row per work item, the total is their sum, never under the minimum wage, and the city tier matters', () async {
      await signInAs(_priya);
      final e = await api.priceEstimate(['painter', 'plumber'], null, texts: ['350 sq ft', 'Tap leak fix'], city: 'Pune');
      final items = (e['items'] as List).cast<Map>();
      expect(items.length, 2);
      expect(e['total_low_inr'] as num, greaterThanOrEqualTo(items.fold<num>(0, (s, i) => s + (i['min_wage_total'] as num))));
      for (final i in items) {
        expect(i['low_inr'] as num, lessThan(i['high_inr'] as num));
      }
      final pune = await api.priceEstimate(['painter'], null, texts: ['350 sq ft'], city: 'Pune');
      final town = await api.priceEstimate(['painter'], null, texts: ['350 sq ft'], city: 'Barnala');
      expect(pune['total_median_inr'] as num, greaterThan(town['total_median_inr'] as num));
    });

    test('every job template maps to a sensible size (Wall painting 1 room = 350 sq ft)', () async {
      await signInAs(_priya);
      for (final t in jobTemplates) {
        expect(templateEstimateHint(t.id), isNotNull, reason: '${t.id} needs a size hint');
        final e = await api.priceEstimate([t.trade], null, texts: [estimateText('A common job described in some detail here', hint: templateEstimateHint(t.id))], city: 'Pune');
        expect(e['total_low_inr'] as num, greaterThan(0), reason: t.id);
        expect(e['total_low_inr'] as num, lessThan(e['total_high_inr'] as num), reason: t.id);
      }
      expect(templateEstimateHint('WallPaint'), '350 sq ft');
      final wall = await api.priceEstimate(['painter'], null, texts: [estimateText('Paint the bedroom walls nicely', hint: templateEstimateHint('WallPaint'))], city: 'Pune');
      expect(((wall['items'] as List).first as Map)['basis'], '350 sq ft');
    });

    test("the customer's own numbers win over the template hint, and '|' never reaches the API separator", () {
      expect(estimateText('Paint 500 sq ft of wall', hint: '350 sq ft'), 'Paint 500 sq ft of wall');
      expect(estimateText('Paint the walls', hint: '350 sq ft'), 'Paint the walls 350 sq ft');
      expect(estimateText('Paint | the walls'), 'Paint   the walls');
      expect(estimateText('  Fix it  '), 'Fix it');
    });
  });

  group('urgent jobs', () {
    test('posting: urgent flag, starts now, 2 hour window, the urgent fee is shown', () async {
      await signInAs(_priya);
      final created = await api.createJob(_body(urgent: true));
      expect(created['urgent'], true);
      expect(created['urgent_fee_inr'], 49);
      final job = await api.customerJob(created['id'] as String);
      expect(job['urgent'], true);
      expect(job['urgent_fee_inr'], 49);
      expect(job['urgent_lapsed'], false);
      final until = DateTime.parse(job['urgent_until'] as String);
      expect(until.difference(DateTime.now()).inMinutes, inInclusiveRange(118, 120));
      expect(DateTime.parse(job['scheduled_for'] as String).difference(DateTime.now()).inSeconds.abs(), lessThan(60));
      // a normal job is not urgent and carries no fee
      final normal = await api.customerJob((await api.createJob(_body()))['id'] as String);
      expect(normal['urgent'], false);
      expect(normal['urgent_fee_inr'], 0);
    });

    test('urgent cannot be combined with "send to one worker first" or a team site', () async {
      await signInAs(_priya);
      await expectLater(api.createJob(_body(urgent: true, direct: 'w1')), _apiError('err.urgent_not_allowed'));
      await signInAs(_anil);
      await expectLater(api.createJob(_body(urgent: true, kind: 'team')), _apiError('err.urgent_not_allowed'));
    });

    test('only available workers close by are alerted: "Urgent mason job 0.0 km away"', () async {
      await signInAs(_ramkumar);
      await api.setOnline(false); // not available: no alert
      final id = await _urgentJob();
      await signInAs(_ramesh);
      final mine = (await api.notifications()).where((n) => n['kind'] == 'urgent_job').toList();
      expect(mine, isNotEmpty);
      expect(mine.first['title'], allOf(startsWith('Urgent mason job'), endsWith('km away')));
      expect(mine.first['job_id'], id);
      await signInAs(_ramkumar);
      expect((await api.notifications()).where((n) => n['kind'] == 'urgent_job'), isEmpty);
      await signInAs(_venkat); // an electrician is not told about a mason job
      expect((await api.notifications()).where((n) => n['kind'] == 'urgent_job'), isEmpty);
    });

    test('worker feed pins the urgent job first and the job card says so', () async {
      final id = await _urgentJob();
      await signInAs(_ramesh);
      final feed = await api.workerFeed();
      expect(feed.first['id'], id);
      expect(feed.first['urgent'], true);
      expect(feed.skip(1).every((j) => j['urgent'] != true), true);
      final d = await api.workerJob(id);
      expect(d['urgent'], true);
    });

    test('urgent jobs get 1-2 quick quotes that expire after 30 minutes', () async {
      final id = await _urgentJob();
      await api.demoSkipTime(id, const Duration(seconds: 12)); // the scripted workers answer after ~4 s and ~10 s
      final job = await api.customerJob(id);
      final bids = (job['bids'] as List).cast<Map>();
      expect(bids.length, inInclusiveRange(1, 2));
      for (final b in bids) {
        expect(b['expired'], false);
        expect(DateTime.parse(b['expires_at'] as String).difference(DateTime.now()).inMinutes, inInclusiveRange(28, 30));
      }
      await api.demoSkipTime(id, const Duration(minutes: 31));
      final later = (await api.customerJob(id))['bids'] as List;
      expect(later.every((b) => (b as Map)['expired'] == true), true);
      await expectLater(api.acceptBid(id, (later.first as Map)['id'] as String), _apiError('err.quote_expired'));
    });

    test('a worker who quotes again refreshes the 30 minutes; accepting adds the urgent fee to the payment', () async {
      final id = await _urgentJob();
      await signInAs(_ramesh);
      final q = await api.placeBid(id, 4000, 'u-1');
      expect((await api.workerJob(id))['quote_expires_at'], isNotNull);
      await api.demoSkipTime(id, const Duration(minutes: 31));
      await signInAs(_priya);
      final bid = ((await api.customerJob(id))['bids'] as List).cast<Map>().firstWhere((b) => b['id'] == q['id']);
      expect(bid['expired'], true);
      await expectLater(api.acceptBid(id, q['id'] as String), _apiError('err.quote_expired'));
      await signInAs(_ramesh);
      await api.placeBid(id, 4000, 'u-2'); // re-quote
      await signInAs(_priya);
      final acc = await api.acceptBid(id, q['id'] as String);
      final p = acc['payment'] as Map;
      // v3: 25% advance + Rs 50 visiting fee + Rs 30 fee + 18% GST on both fees + Rs 49 urgent fee (GST-inclusive, its own line)
      expect(p['amount_inr'], 1143.4);
      expect(p['urgent_fee_inr'], 49);
      expect(p['platform_fee_inr'], DemoApi.fee + 50);
      expect(p['fee_gst_inr'], 14.4);
      expect(p['balance_inr'], 3000);
      final paid = await api.payJob(id, 'upi');
      expect(paid['escrow_state'], 'held');
      expect(paid['urgent_fee_inr'], 49);
      // the hire is cancelled before work starts: everything, urgent fee included, goes back
      final out = await api.cancelJob(id);
      expect(out['refunded_inr'], 1143.4);
    });

    test('nobody hired within 2 hours: back to a normal job, quotes stay, no urgent fee, the customer is told', () async {
      final id = await _urgentJob();
      await signInAs(_ramesh);
      final q = await api.placeBid(id, 4200, 'lapse-1');
      await api.demoSkipTime(id, const Duration(hours: 2, minutes: 5));
      await signInAs(_priya);
      final job = await api.customerJob(id);
      expect(job['urgent'], false);
      expect(job['urgent_lapsed'], true);
      expect(job['urgent_fee_inr'], 49, reason: 'the banner says how much is refunded');
      expect(['open', 'bidding'], contains(job['status']));
      final bid = ((job['bids'] as List).cast<Map>()).firstWhere((b) => b['id'] == q['id']);
      expect(bid['expires_at'], isNull);
      expect(bid['expired'], false);
      expect((await api.notifications()).where((n) => n['kind'] == 'urgent_lapsed' && n['job_id'] == id), isNotEmpty);
      final acc = await api.acceptBid(id, q['id'] as String);
      expect((acc['payment'] as Map)['urgent_fee_inr'], 0);
      expect((acc['payment'] as Map)['amount_inr'], 1144.4); // 25% + Rs 50 + Rs 30 + 18% GST on the fees, no urgent fee
      // and a worker no longer sees it pinned
      await signInAs(_ramkumar);
      expect((await api.workerFeed()).where((j) => j['id'] == id && j['urgent'] == true), isEmpty);
    });

    test('a normal job is charged 25% + Rs 50 visiting fee + Rs 30 fee + 18% GST only', () async {
      await signInAs(_priya);
      final id = (await api.createJob(_body()))['id'] as String;
      await signInAs(_ramesh);
      final q = await api.placeBid(id, 4000, 'n-1');
      expect((await api.workerJob(id))['quote_expires_at'], isNull);
      await signInAs(_priya);
      final acc = await api.acceptBid(id, q['id'] as String);
      expect((acc['payment'] as Map)['amount_inr'], 1094.4);
      expect((acc['payment'] as Map)['urgent_fee_inr'], 0);
    });
  });

  group('customer reliability score', () {
    Future<Json> summaryOf(String jobId) async => (await api.workerJob(jobId))['customer_summary'] as Json;

    test('a reliable customer: rating from workers, jobs done, pays on time, no warning', () async {
      await signInAs(_ramesh);
      final s = await summaryOf('j1'); // Priya's open plumber + mason job
      expect(s['name'], 'Priya');
      expect(s['rating'], 4.8);
      expect(s['rating_count'], 14);
      expect(s['jobs_completed'] as int, greaterThan(0));
      expect(s['pay'], 'on_time');
      expect(s['risk'], isNull);
      expect(s['is_new'], false);
      // the feed card carries the same summary
      final card = (await api.workerFeed()).firstWhere((j) => j['id'] == 'j1');
      expect((card['customer_summary'] as Map)['name'], 'Priya');
    });

    test('a risky customer is flagged gently: cancelled 3 of the last 5 jobs', () async {
      await signInAs(_venkat);
      final s = await summaryOf('j2'); // Neha's kitchen rewiring
      expect(s['name'], 'Neha');
      expect(s['cancelled_recent'], 3);
      expect(s['recent_total'], 5);
      expect(s['risk'], 'cancelled');
      expect(s['rating'], 3.4);
    });

    test("a worker's rating of the customer updates the average", () async {
      await signInAs(_selvam); // painted Neha's j5
      await api.rateCustomer('a5', 5, 5, null);
      await signInAs(_venkat);
      final s = await summaryOf('j2');
      expect(s['rating_count'], 7);
      expect(s['rating'], 3.6); // (3.4 x 6 + 5) / 7
    });

    test('a brand new customer is "new" and has no rating; two unpaid quotes make them "often pays late"', () async {
      await api.verifyOtp('9100000098', '123456', role: 'customer', lang: 'en');
      final ids = <String>[];
      for (var i = 0; i < 2; i++) {
        ids.add((await api.createJob(_body()))['id'] as String);
      }
      await signInAs(_ramesh);
      var s = await summaryOf(ids.first);
      expect(s['is_new'], true);
      expect(s['rating'], isNull);
      expect(s['jobs_completed'], 0);
      expect(s['risk'], isNull);
      // accepted but never paid for more than 3 hours, twice
      final bidIds = <String>[];
      for (final (i, id) in ids.indexed) {
        bidIds.add((await api.placeBid(id, 4000, 'late-$i'))['id'] as String);
      }
      await api.verifyOtp('9100000098', '123456', role: 'customer', lang: 'en');
      for (final (i, id) in ids.indexed) {
        await api.acceptBid(id, bidIds[i]);
        await api.demoSkipTime(id, const Duration(hours: 4));
      }
      await signInAs(_ramkumar);
      s = await summaryOf(ids.first);
      expect(s['pay'], 'late');
      expect(s['risk'], 'late_pay');
      expect(s['is_new'], false);
    });
  });
}
