import 'dart:convert';

import 'package:buildcrew/core/api.dart';
import 'package:buildcrew/core/app_state.dart';
import 'package:buildcrew/core/demo_api.dart';
import 'package:buildcrew/core/feed_logic.dart';
import 'package:buildcrew/core/imp2_logic.dart';
import 'package:buildcrew/core/outbox.dart';
import 'package:buildcrew/core/sync.dart';
import 'package:buildcrew/core/theme.dart';
import 'package:buildcrew/features/worker/job_detail.dart';
import 'package:buildcrew/features/worker/quote_submit.dart';
import 'package:buildcrew/features/worker/worker_shell.dart';
import 'package:buildcrew/l10n/gen/app_localizations.dart';
import 'package:buildcrew/widgets/common.dart';
import 'package:buildcrew/widgets/media.dart';
import 'package:buildcrew/widgets/wk5_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Owner request "feed": the compact one-line bonus on the worker home, compact job cards (newest first, a bright
/// "NEW" badge until the job is opened, quoted jobs sink and say "Price sent ₹X") and the quick "Send price" sheet that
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

    test('quoted jobs sink below the unquoted ones, each group keeps its order', () {
      final out = quotedLast([_card('q1', quoted: true), _card('u1'), _card('q2', quoted: true), _card('u2')]);
      expect(out.map((j) => j['id']), ['u1', 'u2', 'q1', 'q2']);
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

    test('suggested price: his earlier quote, else the fair median to ₹50, never below the minimum wage', () {
      expect(suggestedQuote({'my_bid': {'price_inr': 1234}, 'fair_range': {'median': 900}}), 1234);
      expect(suggestedQuote({'fair_range': {'median': 1234, 'min_wage_total': 700}}), 1250);
      expect(suggestedQuote({'fair_range': {'median': 600, 'min_wage_total': 720}}), 750);
      expect(suggestedQuote({'kind': 'team', 'fair_range': {'median': 900}}), isNull);
      expect(suggestedQuote(const {}), isNull);
      expect(minWageFloor({'fair_range': {'min_wage_total': 719.4}}), 720);
      expect(minWageFloor(const {}), isNull);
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
      testWidgets('320 dp at 1.5x text: bonus line and compact cards do not overflow ($lang)', (t) async {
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
      // save / hide stay as 48 dp icon buttons with labels
      expect(find.byTooltip(l.i2SaveLater), findsNWidgets(2));
      expect(find.byTooltip(l.i2NotInterested), findsNWidgets(2));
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

    testWidgets('compact bonus line under "Paisa mila?" (no big card on home); tap -> Earnings with the big card', (t) async {
      tallScreen(t);
      await fresh(t);
      await shell(t);
      expect(find.byKey(const ValueKey('bonusLine')), findsOneWidget);
      expect(find.byKey(const ValueKey('bonusHero')), findsNothing, reason: 'the big card lives on the Earnings tab only');
      expect(top(t, 'balanceConfirm-ap'), lessThan(top(t, 'bonusLine')), reason: 'payment confirmation stays above it');
      await t.tap(find.byKey(const ValueKey('bonusLine')));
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

    testWidgets('quick Send price: blocks below the minimum wage, sends the normal quote, the card says "Price sent" and sinks', (t) async {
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
      final start = int.parse(field.controller!.text);
      expect(start, suggestedQuote(job), reason: 'prefilled like the job screen');
      expect(start, greaterThanOrEqualTo(floor!));

      // below the minimum wage: the button says so and does nothing
      await t.enterText(find.byKey(const ValueKey('quickPrice')), '${floor - 50}');
      await t.pump();
      expect(find.byKey(const ValueKey('quickBelowMin')), findsOneWidget);
      expect(t.widget<PrimaryButton>(find.byKey(const ValueKey('quickSend'))).onPressed, isNull);
      expect(find.text(l.feedMinPrice(inr(floor))), findsOneWidget);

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
      expect(top(t, 'job-jn1'), greaterThan(top(t, 'job-jn3')), reason: 'a quoted job sinks below the ones still waiting for a price');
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
}
