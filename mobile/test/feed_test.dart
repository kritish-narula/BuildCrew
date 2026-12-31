import 'dart:convert';

import 'package:buildcrew/core/api.dart';
import 'package:buildcrew/core/app_state.dart';
import 'package:buildcrew/core/demo_api.dart';
import 'package:buildcrew/core/feed_logic.dart';
import 'package:buildcrew/core/imp2_logic.dart';
import 'package:buildcrew/core/outbox.dart';
import 'package:buildcrew/core/sync.dart';
import 'package:buildcrew/core/theme.dart';
import 'package:buildcrew/features/common/notifications.dart';
import 'package:buildcrew/features/worker/job_detail.dart';
import 'package:buildcrew/features/worker/quote_submit.dart';
import 'package:buildcrew/features/worker/worker_shell.dart';
import 'package:buildcrew/l10n/gen/app_localizations.dart';
import 'package:buildcrew/widgets/common.dart';
import 'package:buildcrew/widgets/design_widgets.dart';
import 'package:buildcrew/widgets/media.dart';
import 'package:buildcrew/widgets/wk5_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Owner request "feed": the compact one-line bonus on the worker home, compact job cards (newest first, a bright
/// "NEW" badge until the job is opened, quoted jobs keep their place and say "Price sent ₹X" - fix6; no fair price on
/// the card - fix6) and the quick "Send price" sheet that
/// sends through the job screen's own path and will not send below the minimum wage.
/// Seed: Ramesh (mason w1) sees jn1 (5 min old, single, voice note), j1 (40 min, two work cards), jn2 (3 h), j6 (20 h),
/// jn3 (26 h); Priya's "Paisa mila?" job jp sits at the top of his home.
const _ramesh = '9200000001';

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

String _ago(Duration d) => DateTime.now().subtract(d).toIso8601String();

Json _card(String id, {Duration age = const Duration(minutes: 5), bool quoted = false, num? myPrice, String kind = 'single', int works = 1, Map? direct}) => {
      'id': id, 'kind': kind, 'thumbnails': <String>[], 'trades': [{'code': 'mason'}], 'locality': 'Kothrud', 'distance_km': 1.2,
      'posted_at': _ago(age), 'work_count': works, 'visit_bonus_inr': 20, 'already_bid': quoted, 'my_price_inr': myPrice, 'direct': direct,
    };

void main() {
  DemoApi.requireVoice = false;
  TestWidgetsFlutterBinding.ensureInitialized();

  // ================================================================== pure rules
  group('feed rules', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await SeenJobs.clear();
    });

    test('NEW = posted in the last 24 h, not opened, not quoted', () async {
      expect(isNewJob(_card('a')), isTrue);
      expect(isNewJob(_card('f', age: const Duration(minutes: 1), quoted: true)), isFalse, reason: 'never NEW once he sent a price');
      expect(isNewJob(_card('b', age: const Duration(hours: 23))), isTrue);
      expect(isNewJob(_card('c', age: const Duration(hours: 25))), isFalse, reason: 'older than a day');
      expect(isNewJob(_card('d', quoted: true)), isFalse, reason: 'he already sent a price');
      expect(isNewJob({'id': 'e', 'posted_at': null}), isFalse);
      await SeenJobs.mark('a');
      expect(isNewJob(_card('a')), isFalse, reason: 'opened once: no longer new');
    });

    test('seen jobs survive an app restart (SharedPreferences) and the list is capped', () async {
      await SeenJobs.mark('x1');
      final saved = (await SharedPreferences.getInstance()).getStringList(SeenJobs.prefsKey);
      expect(saved, contains('x1'));
      for (var i = 0; i < SeenJobs.cap + 20; i++) {
        await SeenJobs.mark('n$i');
      }
      expect((await SharedPreferences.getInstance()).getStringList(SeenJobs.prefsKey)!.length, SeenJobs.cap);
      expect(SeenJobs.contains('x1'), isFalse, reason: 'the oldest ids are dropped first');
      expect(SeenJobs.contains('n${SeenJobs.cap + 19}'), isTrue);
    });

    test('fix6: quoted jobs keep their place in the newest-first order (they no longer sink)', () {
      final out = const FeedFilters().apply([
        _card('q1', quoted: true, age: const Duration(minutes: 1)),
        _card('u1', age: const Duration(minutes: 2)),
        _card('q2', quoted: true, age: const Duration(minutes: 3)),
        _card('u2', age: const Duration(minutes: 4)),
      ]);
      expect(out.map((j) => j['id']), ['q1', 'u1', 'q2', 'u2']);
    });

    test('fix6: opening a job (NEW badge gone) never changes the order', () async {
      // fx7: past the 3-minute window opening removes NEW (inside it NEW stays - tested below); the order never moves
      final cards = [_card('a', age: const Duration(minutes: 5)), _card('b', age: const Duration(minutes: 6)), _card('c', age: const Duration(minutes: 7))];
      final before = const FeedFilters().apply(cards).map((j) => j['id']).toList();
      await SeenJobs.mark('a');
      expect(isNewJob(cards.first), isFalse);
      expect(const FeedFilters().apply(cards).map((j) => j['id']).toList(), before);
    });

    test('team, several work cards and hire-again requests open the full job screen', () {
      expect(needsFullDetail(_card('s')), isFalse);
      expect(needsFullDetail(_card('t', kind: 'team')), isTrue);
      expect(needsFullDetail(_card('m', works: 2)), isTrue);
      expect(needsFullDetail(_card('d', direct: {'customer_name': 'Priya'})), isTrue);
    });

    test('newest first is the default order; an old saved "Best for you" is moved to Newest once', () async {
      expect(const FeedFilters().sort, FeedSort.newest);
      final jobs = [_card('old', age: const Duration(hours: 5)), _card('new', age: const Duration(minutes: 2)), _card('mid', age: const Duration(hours: 1))];
      expect(const FeedFilters().apply(jobs).map((j) => j['id']), ['new', 'mid', 'old']);
      SharedPreferences.setMockInitialValues({FeedFilters.legacyPrefsKey: jsonEncode({'km': 3, 'urgent': false, 'when': 'any', 'trade': null, 'sort': 'best'})});
      final f = await FeedFilters.load();
      expect((f.maxKm, f.sort), (3.0, FeedSort.newest), reason: 'his chips are kept, the order becomes Newest');
    });

    test('fx7: the price starts from his own earlier quote only - never from an estimate', () {
      expect(suggestedQuote({'my_bid': {'price_inr': 1234}, 'fair_range': {'median': 900}}), 1234);
      expect(suggestedQuote({'fair_range': {'median': 1234, 'min_wage_total': 700}}), isNull, reason: 'no fair median prefill');
      expect(suggestedQuote({'min_price_inr': 720}), isNull);
      expect(suggestedQuote(const {}), isNull);
      expect(minWageFloor({'min_price_inr': 719.4}), 720);
      expect(minWageFloor({'fair_range': {'min_wage_total': 719.4}}), 720, reason: 'an older server');
      expect(minWageFloor(const {}), isNull);
      expect(lowestQuote({'min_price_inr': 720}), 720);
      expect(lowestQuote(const {}), minQuoteInr);
    });

    test('fx7: Send is blocked when empty or below the minimum wage; −/+ never go under the minimum', () {
      const job = {'min_price_inr': 720};
      expect(quoteBlock(job, null), QuoteBlock.empty);
      expect(quoteBlock(job, 50), QuoteBlock.empty);
      expect(quoteBlock(job, 700), QuoteBlock.belowMin);
      expect(quoteBlock(job, 720), isNull);
      expect(quoteBlock(const {}, 100), isNull);
      expect(nudgePrice(null, 100, 100), 100, reason: 'empty + = first ₹100 step');
      expect(nudgePrice(null, 100, 720), 720, reason: 'or the minimum allowed');
      expect(nudgePrice(null, 50, 100), 100);
      expect(nudgePrice(800, -100, 720), 720, reason: '− never below the minimum');
      expect(nudgePrice(800, 100, 720), 900);
    });

    test('fx7: NEW for the first 3 minutes even after opening; after that only until opened', () async {
      final now = DateTime.now();
      final j = _card('o1', age: const Duration(minutes: 1));
      await SeenJobs.mark('o1');
      expect(isNewJob(j, now: now), isTrue, reason: 'opened 1 min after posting: still NEW');
      expect(isNewJob(j, now: now.add(const Duration(minutes: 1, seconds: 50))), isTrue, reason: 'still inside 3 min');
      expect(isNewJob(j, now: now.add(const Duration(minutes: 2, seconds: 10))), isFalse, reason: 'past 3 min and opened');
      final k = _card('o2', age: const Duration(minutes: 10));
      expect(isNewJob(k, now: now), isTrue, reason: 'not opened yet');
      await SeenJobs.mark('o2');
      expect(isNewJob(k, now: now), isFalse);
      expect(isNewJob({..._card('o3'), 'posted_at': now.add(const Duration(seconds: 30)).toIso8601String()}, now: now), isTrue,
          reason: 'a phone clock a little behind the server');
    });

    test('fx7: freshness and feed sections by posted time', () {
      expect(freshness(const Duration(minutes: 5)), JobFreshness.hot);
      expect(freshness(const Duration(minutes: 14, seconds: 59)), JobFreshness.hot);
      expect(freshness(const Duration(minutes: 15)), JobFreshness.recent);
      expect(freshness(const Duration(minutes: 59)), JobFreshness.recent);
      expect(freshness(const Duration(hours: 2)), JobFreshness.old);
      final now = DateTime(2026, 12, 30, 15, 0);
      expect(feedBucket(DateTime(2026, 12, 30, 14, 30), now: now), FeedBucket.justNow);
      expect(feedBucket(DateTime(2026, 12, 30, 9, 0), now: now), FeedBucket.today);
      expect(feedBucket(DateTime(2026, 12, 29, 23, 0), now: now), FeedBucket.yesterday);
      expect(feedBucket(DateTime(2026, 12, 27, 9, 0), now: now), FeedBucket.older);
    });

    test('fx7: strictly newest first, whatever was opened, quoted or urgent', () async {
      final jobs = [
        {..._card('u', age: const Duration(hours: 3)), 'urgent': true},
        _card('q', age: const Duration(minutes: 30), quoted: true),
        _card('n', age: const Duration(seconds: 20)),
        _card('o', age: const Duration(days: 2)),
        _card('y', age: const Duration(hours: 20)),
      ];
      await SeenJobs.mark('n');
      expect(const FeedFilters().apply(jobs).map((j) => j['id']), ['n', 'q', 'u', 'y', 'o']);
    });
  });

  // ================================================================== widgets
  group('compact widgets', () {
    setUp(() async {
      _installMocks();
      SharedPreferences.setMockInitialValues({});
      await SeenJobs.clear();
    });

    testWidgets('bonus line: one row with the amount on the right; tap opens', (t) async {
      var taps = 0;
      await t.pumpWidget(_app(Scaffold(
          body: ListView(padding: const EdgeInsets.all(16), children: [
        BonusLine(bonus: const {'this_month_inr': 56, 'this_month_jobs': 3, 'pending_inr': 20, 'awaiting_rating_up_to_inr': 20, 'max_per_job_inr': 20}, onTap: () => taps++),
      ]))));
      await t.pump();
      final l = L.of(t.element(find.byType(BonusLine)));
      expect(find.text(l.wk5BonusHeroTitle), findsOneWidget);
      expect(find.text('+₹56'), findsOneWidget);
      // nothing else on it: no waiting lines, no nudge box
      expect(find.text(l.wk5BonusWaitingPay(inr(20))), findsNothing);
      expect(find.text(l.wk5BonusNudge(inr(20))), findsNothing);
      expect(t.getSize(find.byKey(const ValueKey('bonusLine'))).height, inInclusiveRange(56, 80));
      await t.tap(find.byKey(const ValueKey('bonusLine')));
      expect(taps, 1);
    });

    testWidgets('bonus line at ₹0 (or not loaded yet): "+₹20/job", still one line', (t) async {
      await t.pumpWidget(_app(const Scaffold(
          body: Column(children: [
        BonusLine(bonus: {'this_month_inr': 0, 'this_month_jobs': 0, 'max_per_job_inr': 20}),
        BonusLine(bonus: null),
      ]))));
      await t.pump();
      final l = L.of(t.element(find.byType(BonusLine).first));
      expect(find.text(l.feedPerJob(inr(20))), findsNWidgets(2));
      expect(l.feedPerJob(inr(20)), '+₹20/job');
      expect(find.text('₹0'), findsNothing);
    });

    for (final lang in const ['en', 'hi']) {
      testWidgets('320 dp at 1.5x text: bonus line, summary strip, cards v3 and the empty feed do not overflow ($lang)', (t) async {
        t.view.physicalSize = const Size(960, 3600);
        t.view.devicePixelRatio = 3;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        await t.pumpWidget(_app(
          Scaffold(
            body: ListView(padding: const EdgeInsets.all(16), children: [
              const BonusLine(bonus: {'this_month_inr': 12345, 'this_month_jobs': 9}),
              const SizedBox(height: 12),
              JobCard(job: _card('n1'), isNew: true, onTap: () {}, onQuote: () {}, onSave: () {}, onHide: () {}, lang: lang),
              const SizedBox(height: 12),
              JobCard(job: {..._card('q1', quoted: true, myPrice: 1450), 'urgent': true, 'audio': {'url': 'asset:x.ogg', 'duration_sec': 21}},
                  onTap: () {}, onSave: () {}, onHide: () {}, lang: lang),
              const SizedBox(height: 12),
              JobCard(job: _card('d1', direct: {'customer_name': 'Priya Sharma'}), workerName: 'Ramesh', onTap: () {}, onDecline: () {}, lang: lang),
              const SizedBox(height: 12),
              HomeSummaryStrip(bonus: const {'this_month_inr': 12345, 'this_month_jobs': 9}, onBonus: () {}, todoCount: 14, onTodo: () {}),
              const SizedBox(height: 12),
              JobCard(
                  job: {..._card('f1', works: 3), 'trades': [{'code': 'electrician'}, {'code': 'carpenter'}, {'code': 'painter'}], 'urgent': true,
                    'fair_low_inr': 11000, 'fair_high_inr': 17500, 'scheduled_for': DateTime.now().toIso8601String(), 'time_slot': 'morning', 'saved': true},
                  isNew: true, saved: true, onTap: () {}, onQuote: () {}, onSave: () {}, onHide: () {}, lang: lang),
              const SizedBox(height: 12),
              FeedEmptyState(onCheckAgain: () {}, onClearFilters: () {}),
            ]),
          ),
          lang: lang,
          textScale: 1.5,
        ));
        await t.pump(const Duration(milliseconds: 300));
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('compact card: NEW badge, orange Send price; a quoted job shows "Price sent ₹X" instead', (t) async {
      var quoted = 0, opened = 0;
      await t.pumpWidget(_app(Scaffold(
          body: ListView(padding: const EdgeInsets.all(16), children: [
        JobCard(job: _card('n1'), isNew: true, onTap: () => opened++, onQuote: () => quoted++, onSave: () {}, onHide: () {}, lang: 'en'),
        JobCard(job: _card('q1', quoted: true, myPrice: 1450), onTap: () {}, onSave: () {}, onHide: () {}, lang: 'en'),
      ]))));
      await t.pump(const Duration(milliseconds: 300));
      final l = L.of(t.element(find.byType(JobCard).first));
      expect(find.byKey(const ValueKey('newBadge-n1')), findsOneWidget);
      expect(find.byKey(const ValueKey('newBadge-q1')), findsNothing);
      expect(find.text(l.feedNewBadge), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('quickQuote-n1')));
      expect((quoted, opened), (1, 0), reason: 'the button opens the quick sheet, not the job');
      await t.tap(find.byKey(const ValueKey('jobTitle-n1')));
      expect(opened, 1, reason: 'the card itself still opens the full job');
      expect(find.byKey(const ValueKey('quickQuote-q1')), findsNothing);
      expect(find.byKey(const ValueKey('priceSent-q1')), findsOneWidget);
      expect(find.text(l.feedPriceSent(inr(1450))), findsOneWidget);
      // save / hide moved into a labelled 48 dp ⋮ menu on every card
      expect(find.byTooltip(l.dsMoreOptions), findsNWidgets(2));
      await t.tap(find.byKey(const ValueKey('jobMore-n1')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('markSave')), findsOneWidget);
      expect(find.byKey(const ValueKey('markHide')), findsOneWidget);
      expect(find.text(l.i2SaveLater), findsOneWidget);
      expect(find.text(l.i2NotInterested), findsOneWidget);
      expect(opened, 1, reason: 'opening the menu does not open the job');
    });

    testWidgets('card v3: no fair price (fix6), the bonus pill, trades on line 1, menu picks call save / hide', (t) async {
      var saves = 0, hides = 0;
      await t.pumpWidget(_app(Scaffold(
          body: ListView(padding: const EdgeInsets.all(16), children: [
        JobCard(
            job: {..._card('f1', works: 2), 'trades': [{'code': 'plumber'}, {'code': 'mason'}], 'fair_low_inr': 1100, 'fair_high_inr': 1750},
            isNew: true, onTap: () {}, onQuote: () {}, onSave: () => saves++, onHide: () => hides++, lang: 'en'),
        JobCard(job: {..._card('t1', kind: 'team'), 'fair_low_inr': 900, 'fair_high_inr': 1200}, onTap: () {}, lang: 'en'),
      ]))));
      await t.pump(const Duration(milliseconds: 300));
      final l = L.of(t.element(find.byType(JobCard).first));
      expect(find.byKey(const ValueKey('jobFair-f1')), findsNothing, reason: 'fix6: the fair range is shown where the price is chosen');
      expect(find.textContaining('Fair'), findsNothing);
      expect(find.textContaining('1,100'), findsNothing);
      expect(find.byKey(const ValueKey('jobFair-t1')), findsNothing);
      expect(find.byType(BonusPill), findsOneWidget, reason: 'the homeowner job keeps its bonus pill; the team job has none');
      expect(find.text('${l.tradePlumber} · ${l.tradeMason}'), findsOneWidget);
      expect(find.textContaining(l.workCount(2)), findsOneWidget, reason: '"2 tasks" sits on the time line');
      await t.tap(find.byKey(const ValueKey('jobMore-f1')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      await t.tap(find.byKey(const ValueKey('markSave')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(saves, 1);
      await t.tap(find.byKey(const ValueKey('jobMore-f1')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      await t.tap(find.byKey(const ValueKey('markHide')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(hides, 1);
    });

    testWidgets('fx7: the posted-time chip leads every card - words and colour by age', (t) async {
      t.view.physicalSize = const Size(800, 3000); // all four cards built (the list is lazy)
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.pumpWidget(_app(Scaffold(
          body: ListView(padding: const EdgeInsets.all(16), children: [
        JobCard(job: _card('h1', age: const Duration(minutes: 5)), isNew: true, onTap: () {}, onQuote: () {}, lang: 'en'),
        JobCard(job: _card('r1', age: const Duration(minutes: 40)), onTap: () {}, onQuote: () {}, lang: 'en'),
        JobCard(job: _card('o1', age: const Duration(hours: 3)), onTap: () {}, onQuote: () {}, lang: 'en'),
        JobCard(job: _card('j1', age: const Duration(seconds: 10)), onTap: () {}, onQuote: () {}, lang: 'en'),
      ]))));
      await t.pump(const Duration(milliseconds: 300));
      final l = L.of(t.element(find.byType(JobCard).first));
      expect(find.text(l.fxPostedAgo(l.fxMinAgo(5))), findsOneWidget);
      expect(l.fxPostedAgo(l.fxMinAgo(5)), 'Posted 5 min ago');
      expect(l.fxMinAgo(1), '1 min ago');
      expect(find.text(l.fxPostedAgo(l.fxMinAgo(40))), findsOneWidget);
      expect(find.text(l.fxPostedAgo(l.fxHrAgo(3))), findsOneWidget);
      expect(find.text(l.fxPostedAgo(l.fxJustNow)), findsOneWidget);
      Color ink(String id) => t.widget<Text>(find.descendant(of: find.byKey(ValueKey('jobPosted-$id')), matching: find.byType(Text))).style!.color!;
      expect(ink('h1'), BC.brandDark, reason: '< 15 min: bright orange');
      expect(ink('r1'), BC.ink, reason: '< 1 h: normal');
      expect(ink('o1'), BC.inkMuted, reason: 'older: muted grey');
      // the chip sits on the top row, above the summary, with the NEW pill on the same row
      final chip = t.getRect(find.byKey(const ValueKey('jobPosted-h1')));
      expect(chip.top, lessThan(t.getTopLeft(find.byKey(const ValueKey('jobTitle-h1'))).dy));
      expect(t.getCenter(find.byKey(const ValueKey('newBadge-h1'))).dy, moreOrLessEquals(chip.center.dy, epsilon: 6));
      // the place line no longer carries the time: just "Kothrud · 1.2 km"
      expect(find.text('Kothrud · ${l.kmAway('1.2')}'), findsNWidgets(4));
    });

    testWidgets('fx7: hindi plurals and words for the posted time', (t) async {
      await t.pumpWidget(_app(Scaffold(body: JobCard(job: _card('h1', age: const Duration(hours: 1, minutes: 5)), onTap: () {}, lang: 'hi')), lang: 'hi'));
      await t.pump(const Duration(milliseconds: 300));
      final l = L.of(t.element(find.byType(JobCard)));
      expect(l.fxHrAgo(1), '1 घंटा पहले');
      expect(l.fxHrAgo(2), '2 घंटे पहले');
      expect(find.text(l.fxPostedAgo(l.fxHrAgo(1))), findsOneWidget);
    });

    testWidgets('summary strip: bonus + To do side by side; no to-do -> the bonus tile alone; taps open', (t) async {
      var bonus = 0, todo = 0;
      await t.pumpWidget(_app(Scaffold(
          body: ListView(padding: const EdgeInsets.all(16), children: [
        HomeSummaryStrip(bonus: const {'this_month_inr': 16, 'this_month_jobs': 1}, onBonus: () => bonus++, todoCount: 4, todoDetail: '⭐ 4 to rate', onTodo: () => todo++),
        const SizedBox(height: 12),
        HomeSummaryStrip(key: const ValueKey('stripNoTodo'), bonus: null, onBonus: () {}, todoCount: 0, onTodo: () {}),
      ]))));
      await t.pump();
      final l = L.of(t.element(find.byType(HomeSummaryStrip).first));
      expect(find.text('+₹16'), findsOneWidget);
      expect(find.text(l.feedPerJob(inr(20))), findsOneWidget, reason: 'not loaded / ₹0: "+₹20/job"');
      expect(find.byKey(const ValueKey('todoTile')), findsOneWidget, reason: 'only the strip with something to do');
      expect(find.byKey(const ValueKey('todoTileCount')), findsOneWidget);
      final tile = t.getRect(find.byKey(const ValueKey('bonusTile')).first);
      final td = t.getRect(find.byKey(const ValueKey('todoTile')));
      expect(td.top, moreOrLessEquals(tile.top, epsilon: 1), reason: 'one row');
      expect(tile.height, inInclusiveRange(56, 84));
      final alone = t.getRect(find.descendant(of: find.byKey(const ValueKey('stripNoTodo')), matching: find.byKey(const ValueKey('bonusTile'))));
      expect(alone.width, greaterThan(tile.width), reason: 'without a to-do the bonus takes the full width');
      await t.tap(find.byKey(const ValueKey('bonusTile')).first);
      await t.tap(find.byKey(const ValueKey('todoTile')));
      expect((bonus, todo), (1, 1));
    });

    testWidgets('empty feed: friendly message, "Check again", and "Clear filters" while a chip is on', (t) async {
      var again = 0, cleared = 0;
      await t.pumpWidget(_app(Scaffold(
          body: ListView(children: [
        FeedEmptyState(onCheckAgain: () => again++, onClearFilters: () => cleared++),
      ]))));
      await t.pump();
      final l = L.of(t.element(find.byType(FeedEmptyState)));
      expect(find.text(l.dsEmptyTitle), findsOneWidget);
      expect(find.text(l.dsEmptyBody), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('feedEmptyRetry')));
      await t.tap(find.byKey(const ValueKey('feedEmptyClear')));
      expect((again, cleared), (1, 1));
    });
  });

  // ================================================================== the worker home on the demo backend
  group('worker home feed', () {
    late AppState state;
    setUpAll(() async {
      AppImage.allowNetwork = false;
      SharedPreferences.setMockInitialValues({});
      _installMocks();
      state = await AppState.load();
      SyncService.current?.stop();
      await Outbox.instance.init(state.api);
    });
    setUp(() {
      _installMocks();
      BonusHero.countUp = false;
    });
    tearDown(() => BonusHero.countUp = true);

    Future<void> fresh(WidgetTester t) async {
      await t.runAsync(() async {
        await (state.api as DemoApi).reset();
        await SeenJobs.clear();
        await const FeedFilters().save();
        await state.setLanguage('en');
        await state.switchAccount(_ramesh);
      });
    }

    void tallScreen(WidgetTester t) {
      t.view.physicalSize = const Size(720, 5600); // 360 x 2800: the whole feed is built (lazy lists skip off-screen cards)
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
    }

    Future<void> shell(WidgetTester t) async {
      await t.pumpWidget(_app(WorkerShell(state: state)));
      await _settle(t, 3000);
    }

    Future<void> done(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      SyncService.current?.stop();
      await _settle(t, 2000);
    }

    double top(WidgetTester t, String key) => t.getTopLeft(find.byKey(ValueKey(key))).dy;

    testWidgets('greeting top bar, then "Paisa mila?", then the bonus + To do strip (no big card on home); bonus tap -> Earnings', (t) async {
      tallScreen(t);
      await fresh(t);
      await shell(t);
      final l = L.of(t.element(find.byType(JobsTab)));
      expect(find.text(l.hello('Ramesh')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const ValueKey('homeTopBar')), matching: find.byType(NotificationBell)), findsOneWidget);
      expect(find.byKey(const ValueKey('bonusTile')), findsOneWidget);
      expect(find.byKey(const ValueKey('bonusLine')), findsNothing, reason: 'the strip replaces the separate bonus line on home');
      expect(find.byKey(const ValueKey('todoTile')), findsOneWidget, reason: 'Ramesh has older jobs to rate');
      expect(find.byKey(const ValueKey('bonusHero')), findsNothing, reason: 'the big card lives on the Earnings tab only');
      expect(top(t, 'homeTopBar'), lessThan(top(t, 'balanceConfirm-ap')));
      expect(top(t, 'balanceConfirm-ap'), lessThan(top(t, 'bonusTile')), reason: 'payment confirmation stays above it');
      expect(top(t, 'bonusTile'), moreOrLessEquals(top(t, 'todoTile'), epsilon: 1), reason: 'bonus and To do share one row');
      expect(top(t, 'bonusTile'), lessThan(top(t, 'chipNear')));
      await t.tap(find.byKey(const ValueKey('bonusTile')));
      await _settle(t, 2500);
      expect(find.byKey(const ValueKey('bonusHero')), findsOneWidget);
      await done(t);
    });

    testWidgets('feed: newest first, "N new jobs" header, NEW badge until the job is opened', (t) async {
      tallScreen(t);
      await fresh(t);
      await shell(t);
      final l = L.of(t.element(find.byType(JobsTab)));
      for (final id in const ['jn1', 'j1', 'jn2', 'j6', 'jn3']) {
        expect(find.byKey(ValueKey('job-$id')), findsOneWidget, reason: id);
      }
      expect(top(t, 'job-jn1'), lessThan(top(t, 'job-j1')));
      expect(top(t, 'job-j1'), lessThan(top(t, 'job-jn2')));
      expect(top(t, 'job-jn2'), lessThan(top(t, 'job-j6')));
      expect(top(t, 'job-j6'), lessThan(top(t, 'job-jn3')));
      expect(find.byKey(const ValueKey('newBadge-jn1')), findsOneWidget);
      expect(find.byKey(const ValueKey('newBadge-j6')), findsOneWidget, reason: '20 h old is still new');
      expect(find.byKey(const ValueKey('newBadge-jn3')), findsNothing, reason: 'posted yesterday (26 h)');
      expect(find.byKey(const ValueKey('newJobsCount')), findsOneWidget);
      expect(find.text(l.feedNewCount(4)), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('jobTitle-jn1')));
      await _settle(t, 3000);
      expect(find.byType(JobDetailScreen), findsOneWidget);
      Navigator.of(t.element(find.byType(JobDetailScreen))).pop();
      await _settle(t, 2500);
      expect(find.byKey(const ValueKey('newBadge-jn1')), findsNothing, reason: 'opened: no longer new');
      expect(find.text(l.feedNewCount(3)), findsOneWidget);
      expect(SeenJobs.contains('jn1'), isTrue);
      final saved = await t.runAsync(() async => (await SharedPreferences.getInstance()).getStringList(SeenJobs.prefsKey));
      expect(saved, contains('jn1'), reason: 'remembered on the phone');
      await done(t);
    });

    testWidgets('quick Send price: blocks below the minimum wage, sends the normal quote, the card says "Price sent" and keeps its place', (t) async {
      tallScreen(t);
      await fresh(t);
      final job = (await t.runAsync(() => state.api.workerJob('jn1')))!;
      final floor = minWageFloor(job);
      expect(floor, isNotNull, reason: 'the demo job has a minimum wage for its days');
      await shell(t);
      final l = L.of(t.element(find.byType(JobsTab)));

      await t.tap(find.byKey(const ValueKey('quickQuote-jn1')));
      await _settle(t, 2000);
      expect(find.byKey(const ValueKey('quickQuoteSheet')), findsOneWidget);
      expect(find.byType(JobDetailScreen), findsNothing, reason: 'quoted right from the feed');
      final field = t.widget<TextField>(find.byKey(const ValueKey('quickPrice')));
      expect(field.controller!.text, isEmpty, reason: 'fx7: no prefilled estimate');
      expect(find.text(l.fxTypePrice), findsOneWidget);
      expect(t.widget<PrimaryButton>(find.byKey(const ValueKey('quickSend'))).onPressed, isNull, reason: 'nothing typed yet');
      expect(find.textContaining('Fair'), findsNothing);
      expect(find.textContaining('fair'), findsNothing);
      final start = ((floor! + 99) ~/ 100) * 100 + 100; // a round price above the minimum wage

      // below the minimum wage: a short red line, Send stays off
      await t.enterText(find.byKey(const ValueKey('quickPrice')), '${floor - 50}');
      await t.pump();
      expect(find.byKey(const ValueKey('quickBelowMin')), findsOneWidget);
      expect(t.widget<PrimaryButton>(find.byKey(const ValueKey('quickSend'))).onPressed, isNull);
      expect(find.text(l.fxMinPriceLine(inr(floor))), findsOneWidget);

      // +₹100 / -₹100
      await t.enterText(find.byKey(const ValueKey('quickPrice')), '$start');
      await t.pump();
      await t.ensureVisible(find.byKey(const ValueKey('quickPlus')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('quickPlus')));
      await t.pump();
      expect(t.widget<TextField>(find.byKey(const ValueKey('quickPrice'))).controller!.text, '${start + 100}');
      await t.tap(find.byKey(const ValueKey('quickMinus')));
      await t.pump();
      expect(find.byKey(const ValueKey('quickBelowMin')), findsNothing);
      expect(find.text(l.sendPrice(inr(start))), findsOneWidget);

      await t.ensureVisible(find.byKey(const ValueKey('quickSend')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('quickSend')));
      await _settle(t, 1500);
      expect(find.byKey(const ValueKey('quoteSentDialog')), findsOneWidget, reason: 'the same confirmation as the job screen');
      expect(find.text(l.bidSent(inr(start))), findsOneWidget);
      await t.tap(find.descendant(of: find.byKey(const ValueKey('quoteSentDialog')), matching: find.text(l.ok)));
      await _settle(t, 2500);
      expect(find.byKey(const ValueKey('quickQuoteSheet')), findsNothing);

      final bids = (await t.runAsync(() => state.api.myBids()))!;
      final mine = bids.firstWhere((b) => (b['job'] as Map)['id'] == 'jn1');
      expect((mine['price_inr'], mine['status']), (start, 'pending'));

      expect(find.byKey(const ValueKey('priceSent-jn1')), findsOneWidget);
      expect(find.text(l.feedPriceSent(inr(start))), findsOneWidget);
      expect(find.byKey(const ValueKey('quickQuote-jn1')), findsNothing);
      expect(find.byKey(const ValueKey('newBadge-jn1')), findsNothing);
      expect(top(t, 'job-jn1'), lessThan(top(t, 'job-j1')), reason: 'fix6: a quoted job keeps its newest-first place');
      await done(t);
    });

    testWidgets('fx7: job screen - no fair price, empty price field, Send off until a valid price, minimum-wage block', (t) async {
      tallScreen(t);
      await fresh(t);
      final job = (await t.runAsync(() => state.api.workerJob('jn1')))!;
      final floor = minWageFloor(job)!;
      expect(job.containsKey('fair_range'), isFalse, reason: 'the app is not even sent a range');
      await t.pumpWidget(_app(JobDetailScreen(state: state, jobId: 'jn1')));
      await _settle(t, 3000);
      final l = L.of(t.element(find.byType(JobDetailScreen)));
      expect(find.textContaining('Fair'), findsNothing);
      expect(find.textContaining('fair'), findsNothing);
      expect(find.textContaining('days of work'), findsNothing);
      expect(t.widget<TextField>(find.byKey(const ValueKey('detailPrice'))).controller!.text, isEmpty);
      expect(t.widget<PrimaryButton>(find.byKey(const ValueKey('detailSend'))).onPressed, isNull);
      expect(find.text(l.i2SaveLater), findsOneWidget, reason: 'labelled tool buttons');
      expect(find.text(l.i2NotInterested), findsOneWidget);
      // fx7: the ride to the job's area before he is hired (offline in tests: the straight-line "~" estimate) + Directions
      expect(job['my_home'], isNotNull);
      expect(find.byKey(const ValueKey('travelLine')), findsOneWidget);
      expect(find.textContaining('~'), findsWidgets);
      expect(find.byKey(const ValueKey('mapDirections')), findsOneWidget);
      await t.enterText(find.byKey(const ValueKey('detailPrice')), '${floor - 10}');
      await t.pump();
      expect(find.byKey(const ValueKey('detailBelowMin')), findsOneWidget);
      expect(find.text(l.fxMinPriceLine(inr(floor))), findsOneWidget);
      expect(t.widget<PrimaryButton>(find.byKey(const ValueKey('detailSend'))).onPressed, isNull, reason: 'same rule as the quick sheet');
      await t.enterText(find.byKey(const ValueKey('detailPrice')), '${floor + 50}');
      await t.pump();
      expect(find.byKey(const ValueKey('detailBelowMin')), findsNothing);
      expect(t.widget<PrimaryButton>(find.byKey(const ValueKey('detailSend'))).onPressed, isNotNull);
      await t.pumpWidget(const SizedBox());
      await _settle(t, 1500);
      await done(t);
    });

    testWidgets('fx7: a job opened in its first 3 minutes keeps NEW on the feed', (t) async {
      tallScreen(t);
      await fresh(t);
      final now = DateTime.now();
      final j = {'id': 'fresh1', 'posted_at': now.subtract(const Duration(minutes: 1)).toIso8601String(), 'already_bid': false};
      await t.runAsync(() => SeenJobs.mark('fresh1'));
      expect(isNewJob(j), isTrue);
      expect(isNewJob(j, now: now.add(const Duration(minutes: 3))), isFalse);
      await done(t);
    });

    testWidgets('Send price on a two-card job opens the full job screen', (t) async {
      tallScreen(t);
      await fresh(t);
      await shell(t);
      await t.tap(find.byKey(const ValueKey('quickQuote-j1')));
      await _settle(t, 3000);
      expect(find.byKey(const ValueKey('quickQuoteSheet')), findsNothing);
      expect(find.byType(JobDetailScreen), findsOneWidget);
      Navigator.of(t.element(find.byType(JobDetailScreen))).pop();
      await _settle(t, 2000);
      await done(t);
    });

    testWidgets('"See full details" in the sheet opens the job screen', (t) async {
      tallScreen(t);
      await fresh(t);
      await shell(t);
      await t.tap(find.byKey(const ValueKey('quickQuote-jn2')));
      await _settle(t, 2000);
      await t.ensureVisible(find.byKey(const ValueKey('quickFull')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('quickFull')));
      await _settle(t, 3000);
      expect(find.byType(JobDetailScreen), findsOneWidget);
      Navigator.of(t.element(find.byType(JobDetailScreen))).pop();
      await _settle(t, 2000);
      await done(t);
    });
  });

  // ================================================================== fix6: the demo marketplace never quotes as you
  group('fix6: scripted quotes never use an account signed in on this phone', () {
    late DemoApi api;
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      api = DemoApi()..language = 'en';
    });

    Future<void> signIn(String phone, String role) => api.verifyOtp(phone, '123456', role: role, lang: 'en');

    /// Priya posts an urgent mason job (scripted quotes after ~4 s / ~10 s) and the clock is moved on 12 s.
    Future<String> urgentMasonJob() async {
      await signIn('9100000001', 'customer');
      final d = DateTime.now();
      final day = '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      final id = (await api.createJob({
        'location_lat': 18.5074, 'location_lng': 73.8077, 'address_text': 'Plot 12, Kothrud, Pune', 'city': 'Pune', 'locality': 'Kothrud', 'start_date': day,
        'scheduled_for': d.toUtc().toIso8601String(), 'time_slot': null, 'urgent': true,
        'work_items': [
          {'trade': 'mason', 'description_language': 'en', 'text_description': 'Compound wall corner has collapsed, about 12 ft needs rebuilding today.',
            'photo_keys': ['photos/leak_1.jpg', 'photos/leak_2.jpg'], 'transcript': null, 'audio_key': null},
        ],
      }))['id'] as String;
      await api.demoSkipTime(id, const Duration(seconds: 12));
      return id;
    }

    Future<List<String>> quoters(String id) async =>
        [for (final b in ((await api.customerJob(id))['bids'] as List).cast<Map>()) (b['worker'] as Map)['id'] as String];

    test('the owner signed in as Ramesh before: the customer still gets quotes, none in Ramesh\'s name', () async {
      await signIn(_ramesh, 'worker'); // w1 = the first mason of the sample data (he used to get the first scripted quote)
      final id = await urgentMasonJob();
      final who = await quoters(id);
      expect(who, isNotEmpty, reason: '"Finding your worker" keeps filling up');
      expect(who, isNot(contains('w1')));
      await signIn(_ramesh, 'worker');
      final card = (await api.workerFeed()).firstWhere((j) => j['id'] == id);
      expect(card['already_bid'], isFalse, reason: 'no "Price sent" he never sent');
      expect((await api.workerJob(id))['my_bid'], isNull);
    });

    test('an older install: a scripted quote already in Ramesh\'s name is taken back when he signs in, another worker quotes', () async {
      final id = await urgentMasonJob(); // only Priya has signed in: the old behaviour, w1 quotes
      expect(await quoters(id), contains('w1'));
      await signIn(_ramesh, 'worker');
      expect((await api.workerFeed()).firstWhere((j) => j['id'] == id)['already_bid'], isFalse);
      expect((await api.workerJob(id))['my_bid'], isNull);
      expect((await api.myBids()).where((b) => (b['job'] as Map)['id'] == id), isEmpty);
      await signIn('9100000001', 'customer');
      final who = await quoters(id);
      expect(who, isNot(contains('w1')));
      expect(who, isNotEmpty);
      expect((await api.notifications()).where((n) => n['kind'] == 'new_quote' && n['job_id'] == id && n['with_user'] == 'w1'), isEmpty);
    });

    test('his own quote is his: a real quote placed from the app is never removed', () async {
      final id = await urgentMasonJob();
      await signIn('9200000002', 'worker'); // Sunil (w2), also a mason
      await api.placeBid(id, 3300, 'fix6-real');
      await signIn('9100000001', 'customer');
      await signIn('9200000002', 'worker');
      final card = (await api.workerFeed()).firstWhere((j) => j['id'] == id);
      expect((card['already_bid'], card['my_price_inr']), (true, 3300));
    });

    test('the feed is newest first with a job just posted on top, and carries no fair price any more', () async {
      final id = await urgentMasonJob();
      await signIn(_ramesh, 'worker');
      final feed = await api.workerFeed();
      final sorted = const FeedFilters().apply(feed.where((j) => j['direct'] == null).toList());
      expect(sorted.first['id'], id);
      for (final j in feed) {
        expect(j.containsKey('fair_low_inr'), isFalse);
      }
      // a quick re-read (the 4 s poll) gives the same order
      final again = const FeedFilters().apply((await api.workerFeed()).where((j) => j['direct'] == null).toList());
      expect(again.map((j) => j['id']).toList(), sorted.map((j) => j['id']).toList());
    });
  });
}
