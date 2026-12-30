import 'package:buildcrew/core/api.dart';
import 'package:buildcrew/core/app_state.dart';
import 'package:buildcrew/core/demo_api.dart';
import 'package:buildcrew/core/outbox.dart';
import 'package:buildcrew/core/sync.dart';
import 'package:buildcrew/core/theme.dart';
import 'package:buildcrew/features/worker/assignment_screen.dart';
import 'package:buildcrew/features/worker/worker_shell.dart';
import 'package:buildcrew/l10n/gen/app_localizations.dart';
import 'package:buildcrew/widgets/media.dart';
import 'package:buildcrew/widgets/wk5_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// wk5 (worker side of payment v3): "Paisa mila?" card on the worker home (above the rating to-do) and on the job screen,
/// Paisa mila -> rate the customer -> bonus celebration, already rated -> no sheet, Nahi mila -> dispute (no rating),
/// the big green bonus banner and the "+ up to ₹20 bonus" pill. Seed: Ramesh (w1) finished job jp for Priya, who marked
/// the ₹900 balance paid by UPI (assignment ap, ₹300 advance held, visit bonus pending).
const _ramesh = '9200000001';
const _priya = '9100000001';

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

const Json _bonus = {
  'month': '2026-12', 'pay_on': '2027-01-01', 'this_month_inr': 56, 'this_month_jobs': 3, 'pending_inr': 20, 'pending_jobs': 1,
  'awaiting_rating_jobs': 1, 'awaiting_rating_up_to_inr': 20, 'max_per_job_inr': 20, 'rating_based': true,
};

Json _feedJob(String kind) => {
      'id': 'jx-$kind', 'kind': kind, 'thumbnails': <String>[], 'trades': [{'code': 'mason'}], 'locality': 'Kothrud', 'distance_km': 1.2,
      'posted_at': DateTime.now().subtract(const Duration(hours: 1)).toIso8601String(), 'work_count': 1, 'visit_bonus_inr': 20,
    };

void main() {
  DemoApi.requireVoice = false;
  TestWidgetsFlutterBinding.ensureInitialized();

  // ================================================================== pure helpers
  group('awaitingBalanceConfirm', () {
    Json a(String state, {String job = 'completed', bool due = true, String adv = 'held', String kind = 'job'}) => {
          'id': 'x', 'kind': kind, 'job': {'status': job},
          'balance': {'state': state, 'due': due, 'advance_state': adv},
        };
    test('done homeowner job, customer silent or says paid -> ask; answered / auto / reported / not done -> no', () {
      expect(awaitingBalanceConfirm(a('due')), isTrue);
      expect(awaitingBalanceConfirm(a('marked')), isTrue);
      expect(awaitingBalanceConfirm(a('confirmed')), isFalse);
      expect(awaitingBalanceConfirm(a('auto', adv: 'released')), isFalse);
      expect(awaitingBalanceConfirm(a('not_paid')), isFalse, reason: 'a "Nahi mila" stays on the job screen');
      expect(awaitingBalanceConfirm(a('marked', job: 'in_progress')), isFalse);
      expect(awaitingBalanceConfirm(a('marked', due: false)), isFalse);
      expect(awaitingBalanceConfirm(a('marked', kind: 'refix')), isFalse);
      expect(awaitingBalanceConfirm({'id': 'team', 'job': {'status': 'completed'}, 'balance': null}), isFalse, reason: 'team escrow has no balance');
    });
    test('customer "paid" first', () {
      final xs = sortBalanceConfirms([
        {'id': '1', 'balance': {'state': 'due'}},
        {'id': '2', 'balance': {'state': 'marked'}},
      ]);
      expect(xs.map((x) => x['id']), ['2', '1']);
    });
  });

  // ================================================================== widgets
  group('bonus widgets', () {
    setUp(() {
      _installMocks();
      BonusHero.countUp = false;
    });
    tearDown(() => BonusHero.countUp = true);

    testWidgets('banner: big amount, pay day, waiting lines, progress, nudge; tap opens', (t) async {
      var taps = 0;
      await t.pumpWidget(_app(Scaffold(body: ListView(padding: const EdgeInsets.all(16), children: [BonusHero(bonus: _bonus, onTap: () => taps++)]))));
      await t.pumpAndSettle();
      final l = L.of(t.element(find.byType(BonusHero)));
      expect(find.text('₹56'), findsOneWidget);
      expect((t.widget<Text>(find.text('₹56')).style?.fontSize ?? 0), greaterThanOrEqualTo(36));
      expect(find.textContaining(l.wk5BonusWaitingRating(inr(20))), findsOneWidget);
      expect(find.textContaining(l.wk5BonusWaitingPay(inr(20))), findsOneWidget);
      expect(find.text(l.wk5BonusProgress('3', inr(56), inr(20))), findsOneWidget);
      expect(find.text(l.wk5BonusNudge(inr(20))), findsOneWidget);
      await t.tap(find.byType(BonusHero));
      expect(taps, 1);
    });

    testWidgets('banner at ₹0: "earn up to ₹20 on every home job"', (t) async {
      await t.pumpWidget(_app(const Scaffold(body: BonusHero(bonus: {'this_month_inr': 0, 'this_month_jobs': 0, 'max_per_job_inr': 20}))));
      await t.pumpAndSettle();
      final l = L.of(t.element(find.byType(BonusHero)));
      expect(find.text('+₹20'), findsOneWidget);
      expect(find.text(l.wk5BonusZero(inr(20))), findsOneWidget);
    });

    testWidgets('count-up runs once and settles (no endless animation)', (t) async {
      BonusHero.countUp = true;
      await t.pumpWidget(_app(const Scaffold(body: BonusHero(bonus: _bonus))));
      await t.pumpAndSettle(); // would time out on a repeating animation
      expect(find.text('₹56'), findsOneWidget);
    });

    for (final lang in const ['en', 'hi']) {
      testWidgets('320 dp at 1.5x text: banner, payment card, pill, strip and success view do not overflow ($lang)', (t) async {
        t.view.physicalSize = const Size(960, 3600);
        t.view.devicePixelRatio = 3;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final a = <String, dynamic>{
          'id': 'ax', 'kind': 'job', 'customer_name': 'Priya Sharma',
          'job': {'status': 'completed', 'trades': ['mason', 'plumber'], 'locality': 'Kothrud'},
          'balance': {'state': 'marked', 'method': 'upi', 'amount_inr': 90000, 'advance_inr': 30000, 'due': true, 'advance_state': 'held', 'customer_name': 'Priya'},
        };
        await t.pumpWidget(_app(
          Scaffold(
            body: ListView(padding: const EdgeInsets.all(16), children: [
              BalanceConfirmCard(a: a, onPaid: () {}, onNotPaid: () {}),
              const SizedBox(height: 12),
              BonusHero(bonus: <String, dynamic>{..._bonus, 'this_month_inr': 12345}),
              const SizedBox(height: 12),
              const BonusHero(bonus: null),
              const SizedBox(height: 12),
              const Wrap(children: [BonusPill(amount: 20)]),
              const SizedBox(height: 12),
              const BonusStrip(max: 20),
              const SizedBox(height: 12),
              BonusSuccessView(balance: const {'advance_inr': 300, 'visit_bonus': {'amount_inr': 16, 'max_inr': 20, 'basis': 'rating', 'status': 'earned', 'pay_on': '2027-01-01'}}, onDone: () {}),
            ]),
          ),
          lang: lang,
          textScale: 1.5,
        ));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      });
    }

    testWidgets('feed card: green "+ up to ₹20 bonus" pill on homeowner jobs', (t) async {
      await t.pumpWidget(_app(Scaffold(
        body: ListView(padding: const EdgeInsets.all(16), children: [
          JobCard(job: _feedJob('single'), onTap: () {}, lang: 'en'),
        ]),
      )));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('bonusPill')), findsOneWidget);
      final l = L.of(t.element(find.byType(JobCard)));
      expect(find.text(l.wk5BonusPill(inr(20))), findsOneWidget);
      final pill = t.widget<Container>(find.byKey(const ValueKey('bonusPill')));
      expect((pill.decoration as BoxDecoration).color, BC.money, reason: 'bright green, not grey');
    });

    testWidgets('success view: rated -> "+₹16 Bonus added! You get it on 1 Jan"; unrated -> "+ up to ₹20"', (t) async {
      await t.pumpWidget(_app(Scaffold(
        body: ListView(children: [
          BonusSuccessView(balance: const {'advance_inr': 25, 'visit_bonus': {'amount_inr': 16, 'max_inr': 20, 'basis': 'rating', 'status': 'earned', 'pay_on': '2027-01-01'}}, onDone: () {}),
        ]),
      )));
      await t.pumpAndSettle();
      final l = L.of(t.element(find.byType(BonusSuccessView)));
      expect(find.text('+₹16'), findsOneWidget);
      expect(find.text(l.wk5SuccessBonusAdded), findsOneWidget);
      expect(find.text(l.wk5SuccessPayOn(bonusPayDay('2027-01-01'))), findsOneWidget);
      expect(find.text(l.wk5SuccessAdvance(inr(25))), findsOneWidget);

      await t.pumpWidget(_app(Scaffold(
        body: ListView(children: [
          BonusSuccessView(balance: const {'advance_inr': 25, 'visit_bonus': {'amount_inr': 20, 'max_inr': 20, 'basis': null, 'status': 'earned', 'pay_on': '2027-01-01'}}, onDone: () {}),
        ]),
      )));
      await t.pumpAndSettle();
      expect(find.text(l.wk5SuccessUpTo(inr(20))), findsOneWidget);
    });
  });

  // ================================================================== flows on the demo backend
  group('worker home: Paisa mila first', () {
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

    /// Fresh seed, [phone] signed in.
    Future<void> fresh(WidgetTester t, {String phone = _ramesh}) async {
      await t.runAsync(() async {
        await (state.api as DemoApi).reset();
        await state.setLanguage('en');
        await state.switchAccount(phone);
      });
    }

    void bigScreen(WidgetTester t) {
      t.view.physicalSize = const Size(720, 2600);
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

    Future<Json> ap(WidgetTester t) async => (await t.runAsync(() => state.api.assignments()))!.firstWhere((a) => a['id'] == 'ap');

    Future<void> tapKey(WidgetTester t, String key, [int ms = 2500]) async {
      final f = find.byKey(ValueKey(key));
      await t.ensureVisible(f);
      await t.pump(const Duration(milliseconds: 100));
      await t.tap(f);
      await _settle(t, ms);
    }

    testWidgets('the payment card is at the top, above the compact bonus line and the rating to-do; the Jobs tab shows a badge', (t) async {
      bigScreen(t);
      await fresh(t);
      await shell(t);
      final l = L.of(t.element(find.byType(JobsTab)));
      final card = find.byKey(const ValueKey('balanceConfirm-ap'));
      expect(card, findsOneWidget);
      expect(find.text(l.wk5PayCardMarked('Priya', inr(900), l.p3MethodUpi)), findsOneWidget);
      expect(find.byKey(const ValueKey('paisaMila-ap')), findsOneWidget);
      expect(find.byKey(const ValueKey('nahiMila-ap')), findsOneWidget);
      // design request: the bonus is a green tile in one row with the "To do" tile (the big bonus card is on the Earnings tab)
      final hero = find.byKey(const ValueKey('bonusTile'));
      expect(hero, findsOneWidget);
      expect(find.byKey(const ValueKey('bonusHero')), findsNothing);
      final todo = find.byKey(const ValueKey('todoTile'));
      expect(todo, findsOneWidget, reason: 'Ramesh has older jobs to rate');
      expect(find.text(l.wkTodoTitle), findsOneWidget);
      expect(t.getTopLeft(card).dy, lessThan(t.getTopLeft(hero).dy));
      expect(t.getTopLeft(hero).dy, moreOrLessEquals(t.getTopLeft(todo).dy, epsilon: 1), reason: 'bonus and the rating to-do share one row');
      expect(t.getTopLeft(hero).dx, lessThan(t.getTopLeft(todo).dx), reason: 'the bonus comes first');
      expect(_jobsBadge(t).isLabelVisible, isTrue);
      await done(t);
    });

    testWidgets('Paisa mila from home -> rate the customer -> "+ up to ₹20" bonus + ₹300 advance; the card goes away', (t) async {
      bigScreen(t);
      await fresh(t);
      await shell(t);
      final l = L.of(t.element(find.byType(JobsTab)));
      await tapKey(t, 'paisaMila-ap');
      expect(find.byKey(const ValueKey('rateCustomerSheet')), findsOneWidget, reason: 'rating is asked right after Paisa mila');
      expect(find.text(l.wk5RateTitle('Priya')), findsOneWidget);
      await t.tap(find.descendant(of: find.byKey(const ValueKey('rateSheetClarity')), matching: find.byType(InkResponse)).at(4));
      await t.pump();
      await t.tap(find.descendant(of: find.byKey(const ValueKey('rateSheetPaid')), matching: find.byType(InkResponse)).at(3));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('rateTag-paid')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('rateSheetSend')));
      await _settle(t, 2500);
      expect(find.byKey(const ValueKey('rateCustomerSheet')), findsNothing);
      expect(find.byKey(const ValueKey('bonusSuccess')), findsOneWidget);
      expect(find.text(l.wk5SuccessUpTo(inr(20))), findsOneWidget, reason: 'Priya has not rated yet: up to ₹20');
      expect(find.text(l.wk5SuccessAdvance(inr(300))), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('bonusSuccessOk')));
      await _settle(t, 2500);
      expect(find.byKey(const ValueKey('balanceConfirm-ap')), findsNothing);
      expect(_jobsBadge(t).isLabelVisible, isFalse);

      final a = await ap(t);
      expect((a['balance'] as Map)['state'], 'confirmed');
      expect((a['payment'] as Map)['escrow_state'], 'released');
      final r = (a['ratings'] as Map)['worker_to_customer'] as Map;
      expect([r['clarity'], r['timely_payment']], [5, 4]);
      await done(t);
    });

    testWidgets('already rated the customer: no rating sheet, straight to "+₹16 Bonus added!" (Priya gave 4★)', (t) async {
      bigScreen(t);
      await fresh(t, phone: _priya);
      await t.runAsync(() async {
        await state.api.rateWorker('jp', {'quality': 4, 'timeliness': 4, 'behaviour': 4, 'value_for_money': 4});
        await state.switchAccount(_ramesh);
        await state.api.rateCustomer('ap', 5, 5, null);
      });
      await shell(t);
      final l = L.of(t.element(find.byType(JobsTab)));
      await tapKey(t, 'paisaMila-ap');
      expect(find.byKey(const ValueKey('rateCustomerSheet')), findsNothing);
      expect(find.byKey(const ValueKey('bonusSuccess')), findsOneWidget);
      expect(find.text('+₹16'), findsOneWidget);
      expect(find.text(l.wk5SuccessBonusAdded), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('bonusSuccessOk')));
      await _settle(t, 2000);
      await done(t);
    });

    testWidgets('Nahi mila -> confirm -> balance dispute, no rating sheet, no celebration', (t) async {
      bigScreen(t);
      await fresh(t);
      await shell(t);
      await tapKey(t, 'nahiMila-ap', 800);
      expect(find.byKey(const ValueKey('nahiConfirm')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('nahiConfirm')));
      await _settle(t, 2500);
      expect(find.byKey(const ValueKey('rateCustomerSheet')), findsNothing);
      expect(find.byKey(const ValueKey('bonusSuccess')), findsNothing);
      final a = await ap(t);
      expect((a['balance'] as Map)['state'], 'not_paid');
      expect((a['balance'] as Map)['dispute_open'], isTrue);
      expect((a['payment'] as Map)['escrow_state'], 'held', reason: 'the advance stays held');
      expect((a['ratings'] as Map)['worker_to_customer'], isNull);
      await done(t);
    });

    testWidgets('job screen: the same card is at the very top (a notification lands here)', (t) async {
      bigScreen(t);
      await fresh(t);
      await t.pumpWidget(_app(AssignmentScreen(state: state, assignmentId: 'ap')));
      await _settle(t, 2500);
      final card = find.byKey(const ValueKey('balanceConfirm-ap'));
      expect(card, findsOneWidget);
      expect(find.byKey(const ValueKey('workerBalancePrompt')), findsNothing, reason: 'one Paisa mila card, not two');
      expect(find.byKey(const ValueKey('workerSplit')), findsOneWidget);
      expect(t.getTopLeft(card).dy, lessThan(t.getTopLeft(find.byKey(const ValueKey('workerSplit'))).dy));
      await t.pumpWidget(const SizedBox());
      await _settle(t, 1500);
    });

    testWidgets('earnings tab: the big green bonus header is at the very top', (t) async {
      bigScreen(t);
      await fresh(t);
      await shell(t);
      await t.tap(find.descendant(of: find.byType(NavigationBar), matching: find.byType(NavigationDestination)).at(2));
      await _settle(t, 2500);
      final hero = find.byKey(const ValueKey('bonusHero'));
      expect(hero, findsOneWidget);
      final l = L.of(t.element(hero));
      expect(t.getTopLeft(hero).dy, lessThan(t.getTopLeft(find.text(l.availableBalance).first).dy));
      await done(t);
    });
  });
}


/// The Jobs tab badge: the selected tab shows `selectedIcon`, the others `icon` — find whichever is built.
Badge _jobsBadge(WidgetTester t) => t.widget<Badge>(find
    .byWidgetPredicate((w) => w is Badge && (w.key == const ValueKey('jobsPayBadge') || w.key == const ValueKey('jobsPayBadgeSel')))
    .first);
