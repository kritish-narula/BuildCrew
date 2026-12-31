import 'dart:math' as math;

import 'package:buildcrew/core/api.dart';
import 'package:buildcrew/core/app_state.dart';
import 'package:buildcrew/core/demo_api.dart';
import 'package:buildcrew/core/imp2_logic.dart';
import 'package:buildcrew/core/outbox.dart';
import 'package:buildcrew/core/sync.dart';
import 'package:buildcrew/core/theme.dart';
import 'package:buildcrew/features/auth/auth_screens.dart';
import 'package:buildcrew/features/onboarding/onboarding.dart';
import 'package:buildcrew/features/onboarding/walkthrough.dart';
import 'package:buildcrew/features/worker/job_detail.dart';
import 'package:buildcrew/features/worker/worker_shell.dart';
import 'package:buildcrew/l10n/gen/app_localizations.dart';
import 'package:buildcrew/widgets/imp2_widgets.dart';
import 'package:buildcrew/widgets/media.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Worker feed filters / sort, hide + save, earnings insights, first-run walkthrough, accessibility guidelines.
const _ramesh = '9200000001'; // mason w1: jobs in each of the last 4 weeks
const _imran = '9200000003'; // plumber w3: hired again by Priya (a direct request in his feed)
const _newbie = '9200000008'; // brand-new KYC-L0 worker: no earnings yet

Matcher _apiError(String code) => throwsA(isA<ApiException>().having((e) => e.code, 'code', code));

Json _job(String id, {double? km, bool urgent = false, String? start, String? sched, num pay = 1000, num score = 50, String posted = '2026-12-01T10:00:00', List<String> trades = const ['mason']}) => {
      'id': id, 'distance_km': km, 'urgent': urgent, 'start_date': start, 'scheduled_for': sched, 'est_pay_inr': pay, 'match_score': score, 'posted_at': posted,
      'trades': [for (final t in trades) {'code': t}],
    };

String _day(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

// ------------------------------------------------------------------ harness for the widget tests
final Map<String, String> _secure = {};

void _installMocks() {
  final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  m.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (call) async {
    final args = (call.arguments as Map?) ?? const {};
    final key = args['key'] as String?;
    switch (call.method) {
      case 'read':
        return _secure[key];
      case 'write':
        _secure[key!] = args['value'] as String;
        return null;
      case 'delete':
        _secure.remove(key);
        return null;
      case 'containsKey':
        return _secure.containsKey(key);
      case 'readAll':
        return Map<String, String>.of(_secure);
      case 'deleteAll':
        _secure.clear();
        return null;
    }
    return null;
  });
  for (final name in const [
    'com.ryanheise.just_audio.methods',
    'com.ryanheise.audio_session',
    'flutter_tts',
    'com.llfbandit.record/messages',
    'plugin.csdcorp.com/speech_to_text',
    'flutter.baseflow.com/geolocator',
    'dev.fluttercommunity.plus/package_info',
    'plugins.flutter.io/url_launcher',
    'buildcrew/updater',
  ]) {
    m.setMockMethodCallHandler(MethodChannel(name), (call) async => null);
  }
}

Widget _app(Widget home, {String lang = 'en', double textScale = 1.0}) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      locale: Locale(lang),
      supportedLocales: L.supportedLocales,
      localizationsDelegates: const [L.delegate, GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      builder: textScale == 1.0 ? null : (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(textScale)), child: child!),
      home: home,
    );

Future<void> _settle(WidgetTester t, [int ms = 1500]) async {
  for (var i = 0; i < ms ~/ 250; i++) {
    await t.pump(const Duration(milliseconds: 250));
  }
}

void main() {
  DemoApi.requireVoice = false; // the rule has its own test
  TestWidgetsFlutterBinding.ensureInitialized();

  // ================================================================== pure rules
  group('feed filters and sort', () {
    final now = DateTime(2026, 12, 1, 9);
    final today = _day(now), tomorrow = _day(now.add(const Duration(days: 1))), nextWeek = _day(now.add(const Duration(days: 9)));
    final jobs = [
      _job('near', km: 1.2, start: today, pay: 800, score: 70, posted: '2026-12-01T08:00:00'),
      _job('mid', km: 6, start: tomorrow, pay: 3000, score: 90, posted: '2026-12-01T09:00:00', trades: ['mason', 'plumber']),
      _job('far', km: 14, start: nextWeek, pay: 2000, score: 30, posted: '2026-11-30T09:00:00'),
      _job('hot', km: 9, start: today, urgent: true, pay: 1500, score: 55, posted: '2026-12-01T07:00:00', trades: ['plumber']),
      _job('nolocation', km: null, start: today, pay: 500, score: 20, posted: '2026-11-29T07:00:00'),
    ];
    List<String> ids(FeedFilters f) => f.apply(jobs, now: now).map((j) => j['id'] as String).toList();

    test('no chips: everything, newest first - pure recency, an urgent job is not pinned (fix6)', () {
      expect(const FeedFilters().sort, FeedSort.newest);
      expect(ids(const FeedFilters()), ['mid', 'near', 'hot', 'far', 'nolocation']);
    });

    test('"Best for you": urgent first, then score', () {
      expect(ids(const FeedFilters(sort: FeedSort.best)), ['hot', 'mid', 'near', 'far', 'nolocation']);
    });

    test('Near me: within 3 km / within 10 km / any; a job with no known distance is not "near" (fix6: strict)', () {
      expect(ids(const FeedFilters(maxKm: 3)), ['near']);
      expect(ids(const FeedFilters(maxKm: 10)), ['mid', 'near', 'hot']);
      expect(ids(const FeedFilters()).length, 5);
      expect(const FeedFilters(maxKm: 3).matches(_job('edge', km: 3), now), isTrue, reason: 'exactly 3 km is within 3 km');
      expect(const FeedFilters(maxKm: 3).matches(_job('over', km: 3.1), now), isFalse);
    });

    test('distance known: any job with distance_km; an empty feed counts as known', () {
      expect(FeedFilters.distanceKnown(jobs), isTrue);
      expect(FeedFilters.distanceKnown([_job('a'), _job('b')]), isFalse, reason: 'location unknown: Near me asks for it first');
      expect(FeedFilters.distanceKnown(const []), isTrue);
    });

    test('Urgent only', () {
      expect(ids(const FeedFilters(urgentOnly: true)), ['hot']);
    });

    test('Today / Tomorrow / This week', () {
      expect(ids(const FeedFilters(when: FeedWhen.today)).toSet(), {'near', 'hot', 'nolocation'});
      expect(ids(const FeedFilters(when: FeedWhen.tomorrow)), ['mid']);
      expect(ids(const FeedFilters(when: FeedWhen.week)).toSet(), {'near', 'mid', 'hot', 'nolocation'}); // 'far' starts in 9 days
    });

    test('a scheduled time wins over the start date, and earlier open work counts as today', () {
      final sched = DateTime(2026, 12, 2, 10).toUtc().toIso8601String();
      expect(FeedFilters.jobDay(_job('s', start: today, sched: sched)), DateTime(2026, 12, 2));
      final overdue = _job('late', start: _day(now.subtract(const Duration(days: 2))));
      expect(const FeedFilters(when: FeedWhen.today).matches(overdue, now), isTrue);
      expect(const FeedFilters(when: FeedWhen.tomorrow).matches(overdue, now), isFalse);
    });

    test('trade chip keeps jobs with that trade on any line', () {
      expect(ids(const FeedFilters(trade: 'plumber')).toSet(), {'mid', 'hot'});
    });

    test('filters combine', () {
      expect(ids(const FeedFilters(maxKm: 10, when: FeedWhen.today, trade: 'plumber')), ['hot']);
      expect(ids(const FeedFilters(maxKm: 3, urgentOnly: true)), isEmpty);
    });

    test('sort: nearest, highest pay, newest (only "Best for you" lifts urgent)', () {
      expect(ids(const FeedFilters(sort: FeedSort.nearest)), ['near', 'mid', 'hot', 'far', 'nolocation']);
      expect(ids(const FeedFilters(sort: FeedSort.pay)), ['mid', 'far', 'hot', 'near', 'nolocation']);
      expect(ids(const FeedFilters(sort: FeedSort.newest)), ['mid', 'near', 'hot', 'far', 'nolocation']);
    });

    test('newest compares real instants: local times without an offset, UTC with Z / +00:00, unreadable last', () {
      final base = DateTime(2026, 12, 1, 12); // local noon
      final mixed = [
        _job('utc10min', posted: base.subtract(const Duration(minutes: 10)).toUtc().toIso8601String()), // ...Z
        _job('local5min', posted: base.subtract(const Duration(minutes: 5)).toIso8601String()), // no offset
        _job('offset1h', posted: '${base.subtract(const Duration(hours: 1)).toUtc().toIso8601String().replaceFirst('Z', '')}+00:00'),
        _job('local2h', posted: base.subtract(const Duration(hours: 2)).toIso8601String()),
        _job('broken', posted: 'yesterday'),
        {..._job('missing'), 'posted_at': null},
      ];
      final order = const FeedFilters().apply(mixed, now: base).map((j) => j['id']).toList();
      expect(order.take(4).toList(), ['local5min', 'utc10min', 'offset1h', 'local2h']);
      expect(order.skip(4).toSet(), {'broken', 'missing'});
      expect(FeedFilters.postedAt(mixed.first)!.isAtSameMomentAs(base.subtract(const Duration(minutes: 10))), isTrue);
    });

    test('quoted and urgent jobs stay in recency order; the order is the same on every rebuild', () {
      final list = [
        {..._job('quoted', posted: '2026-12-01T11:00:00'), 'already_bid': true, 'my_price_inr': 400},
        _job('older', posted: '2026-12-01T10:00:00'),
        _job('urgentOld', urgent: true, posted: '2026-12-01T09:00:00'),
        _job('newest', posted: '2026-12-01T11:30:00'),
      ];
      final a = const FeedFilters().apply(list, now: now).map((j) => j['id']).toList();
      expect(a, ['newest', 'quoted', 'older', 'urgentOld']);
      expect(const FeedFilters().apply(list.reversed.toList(), now: now).map((j) => j['id']).toList(), a);
      expect(const FeedFilters(sort: FeedSort.best).apply(list, now: now).first['id'], 'urgentOld', reason: '"Best for you" still lifts urgent');
    });

    test('When: scheduled time in UTC or local, start date only, slot jobs, past-due open work', () {
      final schedUtc = DateTime(2026, 12, 2, 1).toUtc().toIso8601String(); // 1 am local tomorrow, written in UTC
      final schedLocal = DateTime(2026, 12, 1, 18).toIso8601String(); // this evening, no offset
      expect(const FeedFilters(when: FeedWhen.tomorrow).matches(_job('u', start: today, sched: schedUtc), now), isTrue);
      expect(const FeedFilters(when: FeedWhen.today).matches(_job('l', start: tomorrow, sched: schedLocal), now), isTrue, reason: 'the time wins');
      expect(const FeedFilters(when: FeedWhen.tomorrow).matches(_job('d', start: tomorrow), now), isTrue);
      expect(const FeedFilters(when: FeedWhen.week).matches(_job('w6', start: _day(now.add(const Duration(days: 6)))), now), isTrue);
      expect(const FeedFilters(when: FeedWhen.week).matches(_job('w7', start: _day(now.add(const Duration(days: 7)))), now), isFalse);
      expect(const FeedFilters(when: FeedWhen.today).matches(_job('none'), now), isFalse, reason: 'no date: cannot be today');
      expect(const FeedFilters().matches(_job('none'), now), isTrue);
    });

    test('a saved trade the worker cannot pick is dropped (another account / a removed skill)', () {
      const f = FeedFilters(trade: 'plumber', urgentOnly: true);
      expect(f.forTrades(['mason', 'plumber']), same(f));
      expect(f.forTrades(['mason', 'helper']).trade, isNull);
      expect(f.forTrades(['plumber']).trade, isNull, reason: 'one skill: no trade chip to undo it with');
      expect(f.forTrades(['mason']).urgentOnly, isTrue, reason: 'the other chips are kept');
      expect(const FeedFilters().forTrades(const []), isA<FeedFilters>());
    });

    test('active only counts chips that hide jobs; cleared() keeps the sort', () {
      expect(const FeedFilters(sort: FeedSort.pay).active, isFalse);
      const f = FeedFilters(maxKm: 3, urgentOnly: true, when: FeedWhen.today, trade: 'mason', sort: FeedSort.pay);
      expect(f.active, isTrue);
      expect(f.cleared().active, isFalse);
      expect(f.cleared().sort, FeedSort.pay);
    });

    test('the choice is remembered between launches', () async {
      SharedPreferences.setMockInitialValues({});
      expect((await FeedFilters.load()).active, isFalse);
      await const FeedFilters(maxKm: 10, urgentOnly: true, when: FeedWhen.tomorrow, trade: 'plumber', sort: FeedSort.nearest).save();
      final back = await FeedFilters.load();
      expect((back.maxKm, back.urgentOnly, back.when, back.trade, back.sort), (10.0, true, FeedWhen.tomorrow, 'plumber', FeedSort.nearest));
      SharedPreferences.setMockInitialValues({FeedFilters.prefsKey: 'not json'});
      expect((await FeedFilters.load()).active, isFalse); // garbage never crashes the feed
      SharedPreferences.setMockInitialValues({FeedFilters.prefsKey: '{"km": "far", "sort": 3}'});
      expect((await FeedFilters.load()).active, isFalse, reason: 'wrong types: defaults');
    });

    test('a v1 choice (before the app update) is migrated once to v2 with the Newest order', () async {
      SharedPreferences.setMockInitialValues({FeedFilters.legacyPrefsKey: '{"km": 10, "urgent": true, "when": "today", "trade": null, "sort": "pay"}'});
      final f = await FeedFilters.load();
      expect((f.maxKm, f.urgentOnly, f.when, f.sort), (10.0, true, FeedWhen.today, FeedSort.newest));
      final p = await SharedPreferences.getInstance();
      expect(p.getString(FeedFilters.prefsKey), isNotNull, reason: 'written under the v2 key');
      await const FeedFilters(sort: FeedSort.pay).save();
      expect((await FeedFilters.load()).sort, FeedSort.pay, reason: 'the v2 choice wins over the old key from now on');
    });
  });

  group('"Best for you" score (mirror of backend worker_extras.match_score)', () {
    const good = {'rating': 4.8, 'pay': 'on_time', 'risk': null};
    test('nearer, urgent, better-paid and better customers score higher', () {
      int s({double? km = 1, bool urgent = false, num pay = 2500, Json? cust = good}) =>
          matchScore(distanceKm: km, urgent: urgent, estPayInr: pay, minWageInr: 1000, cust: cust);
      expect(s(km: 1), greaterThan(s(km: 14)));
      expect(s(km: 14, urgent: true), greaterThan(s(km: 14)));
      expect(s(pay: 2500), greaterThan(s(pay: 1000)));
      expect(s(), greaterThan(s(cust: {'rating': 4.8, 'pay': 'late', 'risk': 'late_pay'})));
    });
    test('always 0..100, and unknown inputs get a neutral middle', () {
      expect(matchScore(urgent: false), inInclusiveRange(0, 100));
      expect(matchScore(distanceKm: 0, urgent: true, estPayInr: 99999, minWageInr: 1, cust: {'rating': 5.0, 'pay': 'on_time'}), 100);
      expect(matchScore(distanceKm: 99, urgent: false, estPayInr: 1, minWageInr: 1000, cust: {'rating': 0.0, 'risk': 'x'}), 0);
    });
  });

  group('insight helpers', () {
    test('months group newest first and keep the row order inside a month', () {
      final g = groupByMonth([
        {'month': '2026-11', 'id': 'a'},
        {'month': '2026-12', 'id': 'b'},
        {'month': '2026-11', 'id': 'c'},
        {'date': '2026-10-05', 'id': 'd'},
      ]);
      expect(g.map((e) => e.$1).toList(), ['2026-12', '2026-11', '2026-10']);
      expect(g[1].$2.map((r) => r['id']).toList(), ['a', 'c']);
    });
    test('bars scale to the best week; a non-zero week never disappears', () {
      expect(barFractions([0, 500, 1000]), [0.0, 0.5, 1.0]);
      expect(barFractions([1, 1000]).first, 0.04);
      expect(barFractions([0, 0]), [0.0, 0.0]);
    });
    test('week label is day/month', () => expect(weekLabel('2026-11-03'), '3/11'));
  });

  // ================================================================== demo backend
  group('hide / save in the demo backend', () {
    late DemoApi api;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      api = DemoApi();
    });
    Future<void> signIn(String phone) => api.verifyOtp(phone, '123456', role: 'worker', lang: 'en');
    Future<List<String>> feedIds() async => [for (final j in await api.workerFeed()) j['id'] as String];

    test('every feed card has a score, an estimated pay and the saved flag', () async {
      await signIn(_ramesh);
      final feed = await api.workerFeed();
      expect(feed, isNotEmpty);
      for (final j in feed) {
        expect(j['match_score'], inInclusiveRange(0, 100));
        expect(j['est_pay_inr'], greaterThan(0));
        expect(j['saved'], isFalse);
      }
    });

    test('hiding with a reason removes the job; undo brings it back; only for this worker', () async {
      await signIn(_ramesh);
      final id = (await api.workerFeed()).firstWhere((j) => j['direct'] == null)['id'] as String;
      await api.hideJob(id, reason: 'low_pay');
      expect(await feedIds(), isNot(contains(id)));
      expect((await api.workerJob(id))['hidden'], isTrue);
      await api.unhideJob(id);
      expect(await feedIds(), contains(id));
      expect((await api.workerJob(id))['hidden'], isFalse);
      // reason is optional, repeat hides are fine, a made-up reason is refused
      await api.hideJob(id);
      await api.hideJob(id, reason: 'too_far');
      await expectLater(api.hideJob(id, reason: 'nope'), _apiError('err.validation'));
      await expectLater(api.hideJob('does-not-exist'), _apiError('err.not_found'));
    });

    test('a "hire again" request cannot be hidden (it is declined instead)', () async {
      await signIn(_ramesh); // Priya's seeded "hire again" request (job jd) is for Ramesh
      final direct = (await api.workerFeed()).where((j) => j['direct'] != null).toList();
      expect(direct, isNotEmpty);
      await expectLater(api.hideJob(direct.first['id'] as String), _apiError('err.validation'));
    });

    test('save for later: listed in saved jobs, flagged in the feed, hiding wins, saving un-hides', () async {
      await signIn(_ramesh);
      final id = (await api.workerFeed()).firstWhere((j) => j['direct'] == null)['id'] as String;
      expect(await api.savedJobs(), isEmpty);
      await api.saveJob(id);
      await api.saveJob(id); // idempotent
      expect((await api.savedJobs()).map((j) => j['id']).toList(), [id]);
      expect((await api.workerFeed()).firstWhere((j) => j['id'] == id)['saved'], isTrue);
      expect((await api.workerJob(id))['saved'], isTrue);
      await api.hideJob(id);
      expect(await api.savedJobs(), isEmpty);
      await api.saveJob(id);
      expect(await feedIds(), contains(id));
      await api.unsaveJob(id);
      expect(await api.savedJobs(), isEmpty);
    });
  });

  group('earnings insights in the demo backend', () {
    late DemoApi api;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      api = DemoApi();
    });

    test('8 weeks oldest first, this vs last week, average per day, best trade and place, history by date', () async {
      await api.verifyOtp(_ramesh, '123456', role: 'worker', lang: 'en');
      final d = await api.earningsInsights();
      final weeks = (d['weeks'] as List).cast<Json>();
      expect(weeks.length, 8);
      final starts = weeks.map((w) => w['start'] as String).toList();
      expect(starts, [...starts]..sort());
      expect(d['this_week_inr'], weeks.last['total_inr']);
      expect(d['last_week_inr'], weeks[6]['total_inr']);
      final in8 = weeks.fold<num>(0, (s, w) => s + (w['total_inr'] as num));
      expect((d['total_8w_inr'] as num) - in8, closeTo(0, 0.01));
      expect(d['days_worked'], greaterThan(0));
      expect(d['avg_per_day_inr'], (in8 / (d['days_worked'] as int)).round());
      expect((d['best_trade'] as Map)['code'], 'mason');
      expect((d['best_locality'] as Map)['name'], isNotEmpty);
      final history = (d['history'] as List).cast<Json>();
      expect(history.length, greaterThanOrEqualTo(4)); // Ramesh has a paid job in each of the last 4 weeks
      final dates = history.map((h) => h['date'] as String).toList();
      expect(dates, [...dates]..sort((a, b) => b.compareTo(a)));
      for (final h in history) {
        expect(h['month'], (h['date'] as String).substring(0, 7));
        expect(h['amount_inr'], greaterThan(0));
        expect(h['customer_name'], isNotEmpty);
      }
      // the earnings tab and the history agree on what was earned
      final e = await api.earnings();
      expect(history.fold<num>(0, (s, h) => s + (h['amount_inr'] as num)), lessThanOrEqualTo((e['total_earned_inr'] as num) + 0.01));
    });

    test('a brand-new worker sees zeros, not errors', () async {
      await api.verifyOtp(_newbie, '123456', role: 'worker', lang: 'en');
      final d = await api.earningsInsights();
      expect((d['weeks'] as List).length, 8);
      expect((d['total_8w_inr'], d['avg_per_day_inr'], d['best_trade'], d['best_locality'], d['change_pct']), (0, 0, null, null, null));
      expect(d['history'], isEmpty);
    });
  });

  // ================================================================== widgets
  group('widgets', () {
    late AppState state;
    setUpAll(() async {
      AppImage.allowNetwork = false;
      SharedPreferences.setMockInitialValues({});
      _installMocks();
      state = await AppState.load();
      SyncService.current?.stop();
      await Outbox.instance.init(state.api);
    });
    setUp(_installMocks);

    Future<void> signIn(String phone) async {
      await state.setLanguage('en');
      await state.switchAccount(phone);
    }

    testWidgets('feed chips: tap "Urgent only", pick a distance, sort; "Clear filters" resets', (t) async {
      FeedFilters f = const FeedFilters();
      await t.pumpWidget(_app(Scaffold(
        body: StatefulBuilder(
          builder: (c, set) => FeedFilterBar(filters: f, trades: const ['mason', 'plumber'], onChanged: (n) => set(() => f = n)),
        ),
      )));
      expect(find.byKey(const ValueKey('chipTrade')), findsOneWidget); // two skills -> trade chip
      expect(find.byKey(const ValueKey('chipClear')), findsNothing);

      await t.ensureVisible(find.byKey(const ValueKey('chipUrgent')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('chipUrgent')));
      await t.pump();
      expect(f.urgentOnly, isTrue);
      expect(find.byKey(const ValueKey('chipClear')), findsOneWidget);

      await t.ensureVisible(find.byKey(const ValueKey('chipNear')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('chipNear')));
      await t.pumpAndSettle();
      await t.tap(find.text('Within 3 km'));
      await t.pumpAndSettle();
      expect(f.maxKm, 3);
      expect(find.text('Within 3 km'), findsOneWidget); // the chip now says it

      await t.ensureVisible(find.byKey(const ValueKey('chipSort')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('chipSort')));
      await t.pumpAndSettle();
      await t.tap(find.text('Highest pay'));
      await t.pumpAndSettle();
      expect(f.sort, FeedSort.pay);

      await t.ensureVisible(find.byKey(const ValueKey('chipClear')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('chipClear')));
      await t.pump();
      expect(f.active, isFalse);
      expect(f.sort, FeedSort.pay); // clearing never changes the sort
    });

    testWidgets('trade chip only for a worker with two or more skills', (t) async {
      await t.pumpWidget(_app(Scaffold(body: FeedFilterBar(filters: const FeedFilters(), trades: const ['mason'], onChanged: (_) {}))));
      expect(find.byKey(const ValueKey('chipTrade')), findsNothing);
    });

    testWidgets('fix6: "Near me" with the location unknown asks for it first; refused = chip stays off, given = the sheet', (t) async {
      FeedFilters f = const FeedFilters();
      var asks = 0;
      var allow = false;
      await t.pumpWidget(_app(Scaffold(
        body: StatefulBuilder(
          builder: (c, set) => FeedFilterBar(
            filters: f,
            trades: const ['mason'],
            onChanged: (n) => set(() => f = n),
            needsLocation: true,
            onNeedLocation: () async {
              asks++;
              return allow;
            },
          ),
        ),
      )));
      await t.tap(find.byKey(const ValueKey('chipNear')));
      await t.pumpAndSettle();
      expect(asks, 1);
      expect(find.text('Within 3 km'), findsNothing, reason: 'no sheet without a location');
      expect(f.maxKm, isNull);
      allow = true;
      await t.tap(find.byKey(const ValueKey('chipNear')));
      await t.pumpAndSettle();
      expect(asks, 2);
      await t.tap(find.text('Within 3 km'));
      await t.pumpAndSettle();
      expect(f.maxKm, 3);
    });

    testWidgets('week bars: eight bars, the best week is the tallest', (t) async {
      final weeks = <Json>[for (var i = 0; i < 8; i++) {'start': '2026-11-03', 'total_inr': i == 5 ? 4000 : (i == 7 ? 1000 : 0)}];
      await t.pumpWidget(_app(Scaffold(body: Padding(padding: const EdgeInsets.all(16), child: WeekBars(weeks: weeks)))));
      double h(int i) => t.getSize(find.byKey(ValueKey('bar$i'))).height;
      expect(find.byType(WeekBars), findsOneWidget);
      expect(h(5), greaterThan(h(7)));
      expect(h(7), greaterThan(h(0)));
      expect(h(0), 3); // an empty week is a thin line, not a missing bar
    });

    for (final kind in const ['customer', 'worker', 'contractor']) {
      testWidgets('walkthrough ($kind): 3 slides, Next moves on, the last button finishes and remembers', (t) async {
        SharedPreferences.setMockInitialValues({});
        final s = (await t.runAsync(AppState.load))!;
        await t.pumpWidget(_app(WalkthroughScreen(state: s, kind: kind)));
        await _settle(t, 500);
        final l = L.of(t.element(find.byType(WalkthroughScreen)));
        expect(find.text(walkthroughText(l, kind, 0).$1), findsOneWidget);
        expect(find.text(l.i2WalkNext), findsOneWidget);
        await t.tap(find.byKey(const ValueKey('walkNext')));
        await _settle(t, 500);
        expect(find.text(walkthroughText(l, kind, 1).$1), findsOneWidget);
        await t.tap(find.byKey(const ValueKey('walkNext')));
        await _settle(t, 500);
        expect(find.text(walkthroughText(l, kind, 2).$1), findsOneWidget);
        expect(find.text(l.i2WalkStart), findsOneWidget);
        expect(s.introSeen.contains(kind), isFalse);
        await t.tap(find.byKey(const ValueKey('walkNext')));
        await _settle(t, 500);
        expect(s.introSeen.contains(kind), isTrue);
        expect((await t.runAsync(() async => (await SharedPreferences.getInstance()).getStringList('intro_seen'))), contains(kind));
      });
    }

    testWidgets('walkthrough: Skip also counts as seen; re-opened from Profile it only closes', (t) async {
      SharedPreferences.setMockInitialValues({});
      final s = (await t.runAsync(AppState.load))!;
      await t.pumpWidget(_app(WalkthroughScreen(state: s, kind: 'worker')));
      await _settle(t, 500);
      await t.tap(find.byKey(const ValueKey('walkSkip')));
      await _settle(t, 500);
      expect(s.introSeen, {'worker'});

      final s2 = (await t.runAsync(AppState.load))!;
      await t.pumpWidget(_app(Builder(builder: (c) => Scaffold(body: Center(child: FilledButton(
          onPressed: () => Navigator.of(c).push(MaterialPageRoute<void>(builder: (_) => WalkthroughScreen(state: s2, kind: 'customer', reopen: true))),
          child: const Text('open')))))));
      await t.tap(find.text('open'));
      await _settle(t, 800);
      expect(find.byType(WalkthroughScreen), findsOneWidget);
      s2.introSeen.clear();
      await t.tap(find.byKey(const ValueKey('walkSkip')));
      await _settle(t, 800);
      expect(find.byType(WalkthroughScreen), findsNothing);
      expect(s2.introSeen, isEmpty); // re-opening never marks anything
    });

    testWidgets('jobs tab: chips under the header, hide asks why and offers Undo, save shows in To do', (t) async {
      t.view.physicalSize = const Size(720, 1600);
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      SharedPreferences.setMockInitialValues({});
      await t.runAsync(() => signIn(_ramesh));
      await t.pumpWidget(_app(WorkerShell(state: state)));
      await _settle(t, 3000);
      // the home starts with the "Paisa mila?" card and the bonus banner (wk5): the chip row may sit below the fold
      await t.scrollUntilVisible(find.byKey(const ValueKey('chipNear')), 300,
          scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first);
      await t.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('chipNear')), findsOneWidget);
      expect(find.byKey(const ValueKey('chipSort')), findsOneWidget);

      // "Not interested" lives in the card's ⋮ menu (design pass)
      final more = find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('jobMore-')).first;
      await t.ensureVisible(more);
      await t.pump(const Duration(milliseconds: 100)); // ensureVisible jumps; lay out before tapping
      await t.tap(more);
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      await t.tap(find.byKey(const ValueKey('markHide')));
      await t.pumpAndSettle();
      expect(find.text('Too far'), findsOneWidget);
      await t.tap(find.text('Low pay'));
      await _settle(t, 1500);
      expect(find.byKey(const ValueKey('hiddenSnack')), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);
      await t.tap(find.text('Undo'));
      await _settle(t, 1500);

      // an impossible chip combination hides everything -> the empty state offers the way out
      // (the header scrolled out of the lazy list while hiding: bring it back first)
      await t.scrollUntilVisible(find.byKey(const ValueKey('chipNear')), -300,
          scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first);
      await t.ensureVisible(find.byKey(const ValueKey('chipNear')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('chipNear')));
      await t.pumpAndSettle();
      await t.tap(find.text('Within 3 km'));
      await _settle(t, 500);
      await t.ensureVisible(find.byKey(const ValueKey('chipUrgent')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('chipUrgent')));
      await _settle(t, 500);
      if (find.byKey(const ValueKey('clearFilters')).evaluate().isNotEmpty) {
        await t.tap(find.byKey(const ValueKey('clearFilters')));
        await _settle(t, 500);
        expect(find.byKey(const ValueKey('chipClear')), findsNothing);
      }
      await t.pumpWidget(const SizedBox());
      SyncService.current?.stop();
      await _settle(t, 2000);
    });

    // ---------------------------------------------------------------- Android tap targets (48 dp) + every tappable has a label
    Future<void> guidelines(WidgetTester t, String name) async {
      final handle = t.ensureSemantics();
      try {
        await expectLater(t, meetsGuideline(androidTapTargetGuideline), reason: '$name: tap targets');
        await expectLater(t, meetsGuideline(labeledTapTargetGuideline), reason: '$name: labelled tap targets');
      } finally {
        handle.dispose();
      }
    }

    for (final (name, make) in <(String, Widget Function(AppState))>[
      ('language', (s) => LanguageScreen(state: s)),
      ('role', (s) => RoleScreen(state: s)),
      ('phone', (s) => PhoneScreen(state: s)),
      ('otp', (s) => OtpScreen(state: s)),
      ('walkthrough worker', (s) => WalkthroughScreen(state: s, kind: 'worker')),
      ('walkthrough customer', (s) => WalkthroughScreen(state: s, kind: 'customer')),
    ]) {
      testWidgets('accessibility guidelines: $name', (t) async {
        t.view.physicalSize = const Size(720, 1600);
        t.view.devicePixelRatio = 2;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        await t.runAsync(() => state.setLanguage('en'));
        await t.pumpWidget(_app(make(state)));
        await _settle(t, 750);
        await guidelines(t, name);
        await t.pumpWidget(const SizedBox());
        await _settle(t, 500);
      });
    }

    for (final (name, tab) in const [('jobs', 0), ('my bids', 1), ('earnings', 2), ('profile', 3)]) {
      testWidgets('accessibility guidelines: worker $name tab', (t) async {
        t.view.physicalSize = const Size(720, 1600);
        t.view.devicePixelRatio = 2;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        await t.runAsync(() => signIn(_ramesh));
        await t.pumpWidget(_app(WorkerShell(state: state)));
        await _settle(t, 2500);
        if (tab > 0) {
          await t.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(tab));
          await _settle(t, 2500);
        }
        await guidelines(t, 'worker $name');
        await t.pumpWidget(const SizedBox());
        SyncService.current?.stop();
        await _settle(t, 2000);
      });
    }

    testWidgets('accessibility guidelines: job detail with the ±50 buttons', (t) async {
      t.view.physicalSize = const Size(720, 1600);
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.runAsync(() => signIn(_ramesh));
      final id = (await t.runAsync(() => state.api.workerFeed()))!.firstWhere((j) => j['direct'] == null)['id'] as String;
      await t.pumpWidget(_app(JobDetailScreen(state: state, jobId: id)));
      await _settle(t, 3000);
      expect(find.byKey(const ValueKey('detailSave')), findsOneWidget);
      // fx7: labelled buttons (text on screen + one semantics label each) instead of bare app-bar icons
      expect(find.descendant(of: find.byKey(const ValueKey('detailSave')), matching: find.text('Save for later')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('detailHide')), matching: find.text('Not interested')), findsOneWidget);
      // the ±50 buttons' labels are checked by the tap-target/label guidelines below once scrolled into view
      final plus = find.bySemanticsLabel('Increase price by ₹50');
      for (var i = 0; i < 10 && plus.evaluate().isEmpty; i++) {
        await t.dragFrom(const Offset(180, 600), const Offset(0, -300));
        await _settle(t, 300);
      }
      await guidelines(t, 'job detail');
      await t.pumpWidget(const SizedBox());
      await _settle(t, 1000);
    });

    test('the grey used for text and icons is AA (4.5:1) on white and on the app background', () {
      double lum(Color c) {
        double ch(double v) => v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
        return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
      }

      double ratio(Color a, Color b) {
        final x = lum(a), y = lum(b);
        return (x > y ? x + 0.05 : y + 0.05) / (x > y ? y + 0.05 : x + 0.05);
      }

      expect(ratio(kInkMuted, Colors.white), greaterThanOrEqualTo(4.5));
      expect(ratio(kInkMuted, BC.bg), greaterThanOrEqualTo(4.5));
      expect(ratio(BC.inkSoft, BC.bg), greaterThanOrEqualTo(4.5));
      expect(ratio(BC.brandDark, BC.brandSoft), greaterThanOrEqualTo(4.5));
    });
  });
}
