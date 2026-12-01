import 'package:buildcrew/core/api.dart';
import 'package:buildcrew/core/connectivity.dart';
import 'package:buildcrew/core/demo_api.dart';
import 'package:buildcrew/core/notif_prefs.dart';
import 'package:buildcrew/core/outbox.dart';
import 'package:buildcrew/features/customer/compare_quotes.dart';
import 'package:buildcrew/features/customer/customer_home.dart';
import 'package:buildcrew/l10n/gen/app_localizations.dart';
import 'package:buildcrew/core/theme.dart';
import 'package:buildcrew/widgets/imp1_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Edit a posted job, offline banner + Outbox count, notification preferences, bookings search, compare quotes.
const _priya = '9100000001'; // customer c1: open job j1, bidding j6
const _neha = '9100000003'; // customer c3: j2 with 3 quotes
const _ramesh = '9200000001'; // mason w1

late DemoApi api;

Future<void> signInAs(String phone) => api.verifyOtp(phone, '123456', role: phone.startsWith('91') ? 'customer' : 'worker', lang: 'en');

Matcher _apiError(String code) => throwsA(isA<ApiException>().having((e) => e.code, 'code', code));

String _day(int n) {
  final d = DateTime.now().add(Duration(days: n));
  return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

const _text = 'Compound wall 40 ft, 5 ft high, 9-inch brick, plaster not needed at all';
const _text2 = 'Compound wall 40 ft and a gate pillar, 5 ft high, 9-inch brick, plaster needed';

Json _body({Json? extra}) => {
      'location_lat': 18.5074, 'location_lng': 73.8077, 'address_text': 'Plot 12, Kothrud, Pune', 'city': 'Pune', 'locality': 'Kothrud',
      'start_date': _day(3),
      'work_items': [
        {'trade': 'mason', 'description_language': 'en', 'text_description': _text, 'photo_keys': ['photos/a.jpg', 'photos/b.jpg'], 'transcript': null,
          'audio_key': 'audio/v1.m4a', 'audio_duration_sec': 14, 'audio_size_bytes': 20480},
      ],
      ...?extra,
    };

/// A fresh open job of Priya's with Ramesh's quote on it. Leaves Priya signed in.
Future<String> _quotedJob() async {
  await signInAs(_priya);
  final id = (await api.createJob(_body()))['id'] as String;
  await signInAs(_ramesh);
  await api.placeBid(id, 4200, 'imp1-${DateTime.now().microsecondsSinceEpoch}');
  await signInAs(_priya);
  return id;
}

Widget _app(Widget home, {String lang = 'en'}) => MaterialApp(
      theme: buildTheme(),
      locale: Locale(lang),
      supportedLocales: L.supportedLocales,
      localizationsDelegates: const [L.delegate, GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      home: home,
    );

void main() {
  DemoApi.requireVoice = false;
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = DemoApi()..language = 'en';
    DemoApi.offline = false;
    ConnectivityMonitor.instance.autoProbe = false;
    ConnectivityMonitor.instance.reset();
    NotifPrefs.instance.clear();
  });

  tearDown(() {
    DemoApi.offline = false;
    ConnectivityMonitor.instance.reset();
  });

  group('edit a posted job', () {
    test('photos, voice note, description and day change; the quoting worker is told and sees "job changed" until he re-quotes', () async {
      final id = await _quotedJob();
      var job = await api.customerJob(id);
      expect(job['can_edit'], true);
      final it = (job['work_items'] as List).first as Map;
      expect((it['photo_ids'] as List).length, 2);
      final r = await api.editJob(id, {
        'work_items': [
          {'id': it['id'], 'text_description': _text2, 'audio_key': 'audio/v2.m4a', 'audio_duration_sec': 22, 'audio_size_bytes': 30720,
            'remove_photo_ids': [(it['photo_ids'] as List).first], 'add_photo_keys': ['photos/c.jpg', 'photos/d.jpg']}
        ],
        'start_date': _day(4), 'time_slot': 'afternoon', 'scheduled_for': DateTime.now().add(const Duration(days: 4)).toUtc().toIso8601String(),
      });
      expect(r['changed'], ['photos', 'voice', 'description', 'schedule']);
      expect(r['notified_workers'], 1);
      job = await api.customerJob(id);
      final wi = (job['work_items'] as List).first as Map;
      expect(wi['text'], _text2);
      expect((wi['photos'] as List).length, 3);
      expect((wi['audio'] as Map)['duration_sec'], 22);
      expect(job['start_date'], _day(4));
      expect(job['edited_at'], isNotNull);

      await signInAs(_ramesh);
      final n = (await api.notifications()).where((x) => x['kind'] == 'job_edited').toList();
      expect(n, isNotEmpty);
      expect(n.first['body'], contains('check before your price stands'));
      expect(((await api.workerJob(id))['my_bid'] as Map)['job_changed'], true);
      expect((await api.myBids()).firstWhere((b) => (b['job'] as Map)['id'] == id)['job_changed'], true);
      await api.placeBid(id, 4200, 'imp1-requote-$id'); // the same price, confirmed again
      expect(((await api.workerJob(id))['my_bid'] as Map)['job_changed'], false);
    });

    test('the same rules as posting: 2-5 photos, 50 characters, a voice note when required, no past dates; a no-op notifies nobody', () async {
      final id = await _quotedJob();
      final it = ((await api.customerJob(id))['work_items'] as List).first as Map;
      final ids = (it['photo_ids'] as List).cast<String>();
      await expectLater(api.editJob(id, {'work_items': [{'id': it['id'], 'remove_photo_ids': [ids.first]}]}), _apiError('err.photos_required'));
      await expectLater(api.editJob(id, {'work_items': [{'id': it['id'], 'add_photo_keys': ['a', 'b', 'c', 'd']}]}), _apiError('err.too_many_photos'));
      await expectLater(api.editJob(id, {'work_items': [{'id': it['id'], 'text_description': 'too short'}]}), _apiError('err.description_short'));
      await expectLater(api.editJob(id, {'start_date': _day(-2)}), _apiError('err.date_in_past'));
      await expectLater(api.editJob(id, {'work_items': [{'id': 'nope', 'text_description': _text2}]}), _apiError('err.not_found'));
      // nothing above changed the job
      expect((await api.customerJob(id))['edited_at'], isNull);
      final same = await api.editJob(id, {'work_items': [{'id': it['id'], 'text_description': _text}]});
      expect(same['changed'], isEmpty);
      expect(same['notified_workers'], 0);
      // a job without a voice note cannot be saved while the rule is on
      await signInAs(_priya);
      final nv = _body();
      ((nv['work_items'] as List).first as Map)['audio_key'] = null;
      final id2 = (await api.createJob(nv))['id'] as String;
      final it2 = ((await api.customerJob(id2))['work_items'] as List).first as Map;
      DemoApi.requireVoice = true;
      try {
        await expectLater(api.editJob(id2, {'work_items': [{'id': it2['id'], 'text_description': _text2}]}), _apiError('err.voice_required'));
        final ok = await api.editJob(id2, {'work_items': [{'id': it2['id'], 'text_description': _text2, 'audio_key': 'audio/x.m4a', 'audio_duration_sec': 8}]});
        expect(ok['changed'], ['voice', 'description']);
      } finally {
        DemoApi.requireVoice = false;
      }
    });

    test('only before a hire; cancelled jobs can be posted again with their photos and voice note; urgent follows the posting rules', () async {
      final id = await _quotedJob();
      final bid = (((await api.customerJob(id))['bids'] as List).first as Map)['id'] as String;
      // urgent on / off
      expect((await api.editJob(id, {'urgent': true}))['changed'], ['urgent']);
      expect((await api.customerJob(id))['urgent'], true);
      expect((await api.editJob(id, {'urgent': false}))['changed'], ['urgent']);
      await api.acceptBid(id, bid);
      final it = ((await api.customerJob(id))['work_items'] as List).first as Map;
      await expectLater(api.editJob(id, {'work_items': [{'id': it['id'], 'text_description': _text2}]}), _apiError('err.job_not_editable'));
      expect((await api.customerJob(id))['can_edit'], false);
      // cancel + post again
      final id2 = (await api.createJob(_body()))['id'] as String;
      await api.cancelJob(id2);
      await expectLater(api.editJob(id2, {'urgent': true}), _apiError('err.job_not_editable'));
      final d = await api.repostDraft(id2);
      final item = (d['items'] as List).first as Map;
      expect(item['trade'], 'mason');
      expect(item['text_description'], _text);
      expect((item['photos'] as List).map((p) => (p as Map)['key']), ['photos/a.jpg', 'photos/b.jpg']);
      expect((item['audio'] as Map)['key'], 'audio/v1.m4a');
      expect(d['address_text'], 'Plot 12, Kothrud, Pune');
      // a "send to one worker first" request cannot become urgent
      final direct = (await api.createJob({..._body(), 'direct_worker_id': 'w1'}))['id'] as String;
      await expectLater(api.editJob(direct, {'urgent': true}), _apiError('err.urgent_not_allowed'));
    });
  });

  group('offline banner', () {
    test('two failures in a row flip to offline, one does not; a queued action flips at once; the way back reports how many were sent', () async {
      final m = ConnectivityMonitor.instance;
      m.reportFailure();
      expect(m.offline, false, reason: 'one flaky request is not "offline"');
      m.reportOk();
      m.reportFailure();
      expect(m.offline, false, reason: 'an answer in between resets the count');
      m.reportFailure();
      expect(m.offline, true);
      m.reportOk();
      await _until(() => m.backOnlineSent != null);
      expect(m.offline, false);
      expect(m.backOnlineSent, 0);

      // an action parked in the Outbox is "offline" at once, is counted, and goes out when the connection is back
      m.reset();
      final id = await _quotedJob();
      await signInAs(_ramesh);
      await Outbox.instance.init(api);
      DemoApi.offline = true;
      final sent = await Outbox.instance.bid(id, 3900);
      expect(sent, false);
      expect(m.offline, true);
      expect(m.pending, 1);
      DemoApi.offline = false;
      m.reportOk();
      await _until(() => m.backOnlineSent != null);
      expect(m.backOnlineSent, 1);
      expect(Outbox.instance.pending, 0);
    });

    testWidgets('the strip shows "offline" with the waiting count, then "Back online", and the screen below is not rebuilt away', (t) async {
      final m = ConnectivityMonitor.instance;
      final key = GlobalKey<_ProbeState>();
      await t.pumpWidget(_app(ConnectivityBanner(child: Scaffold(body: _Probe(key: key)))));
      await t.pump();
      final l = await L.delegate.load(const Locale('en'));
      expect(find.byKey(const ValueKey('offlineBanner')), findsNothing);
      key.currentState!.mark();

      m.reportFailure(strong: true);
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('offlineBanner')), findsOneWidget);
      expect(find.text(l.imp1Offline), findsOneWidget);

      m.reportOk();
      await t.pump();
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('offlineBanner')), findsNothing);
      expect(find.byKey(const ValueKey('backOnlineBanner')), findsOneWidget);
      expect(find.text(l.imp1BackOnline), findsOneWidget);

      m.dismissBackOnline();
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('backOnlineBanner')), findsNothing);
      expect(key.currentState!.marked, true, reason: 'the screen under the strip keeps its state');
    });

    testWidgets('"Updated just now" / "Updated 5 min ago" (amber after 2 min)', (t) async {
      final l = await L.delegate.load(const Locale('en'));
      await t.pumpWidget(_app(Scaffold(body: UpdatedAgo(at: DateTime.now()))));
      expect(find.text(l.imp1UpdatedNow), findsOneWidget);
      await t.pumpWidget(_app(Scaffold(body: UpdatedAgo(at: DateTime.now().subtract(const Duration(minutes: 5))))));
      expect(find.text(l.imp1UpdatedAgo(l.agoMinutes(5))), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });
  });

  group('notification preferences', () {
    test('defaults, save, quiet hours across midnight, categories of every kind', () async {
      await signInAs(_priya);
      final p = NotifPrefs.instance;
      await p.load(api);
      expect(p.on.values.every((v) => v), true);
      expect(p.quietOn, false);
      await p.save(api, cats: {'messages': false}, quiet: {'enabled': true, 'start': '22:00', 'end': '07:00'});
      expect(p.allows('chat_message'), false);
      expect(p.allows('new_quote'), true);
      expect((await api.notificationPrefs())['categories'], containsPair('messages', false));
      expect(((await api.notificationPrefs())['quiet'] as Map)['enabled'], true);
      await expectLater(api.setNotificationPrefs(categories: {'nonsense': false}), _apiError('err.prefs_invalid'));
      // another account has its own copy
      await signInAs(_neha);
      expect((await api.notificationPrefs())['categories'], containsPair('messages', true));

      bool quiet(int h, [int m = 0]) => NotifPrefs.quietAt(true, '22:00', '07:00', DateTime(2026, 6, 1, h, m));
      expect([quiet(23), quiet(2), quiet(6, 59)], [true, true, true]);
      expect([quiet(7), quiet(12), quiet(21, 59)], [false, false, false]);
      expect(NotifPrefs.quietAt(false, '22:00', '07:00', DateTime(2026, 6, 1, 23)), false);
      expect(NotifPrefs.quietAt(true, '13:00', '15:00', DateTime(2026, 6, 1, 14)), true);
      expect(NotifPrefs.quietAt(true, '13:00', '15:00', DateTime(2026, 6, 1, 16)), false);
      // same grouping as the backend
      expect(NotifPrefs.categoryOf('new_quote'), 'quotes');
      expect(NotifPrefs.categoryOf('job_edited'), 'quotes');
      expect(NotifPrefs.categoryOf('payment_released'), 'payments');
      expect(NotifPrefs.categoryOf('chat_message'), 'messages');
      expect(NotifPrefs.categoryOf('referral_reward'), 'offers');
      expect(NotifPrefs.categoryOf('worker_on_way'), 'work');
    });
  });

  group('bookings search + filters', () {
    testWidgets('search narrows every tab, chips filter by trade / status, "no match" offers Clear', (t) async {
      t.view.physicalSize = const Size(720, 3200);
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.runAsync(() => signInAs(_priya));
      final jobs = (await t.runAsync(() => api.customerJobs()))!;
      final l = await L.delegate.load(const Locale('en'));
      final open = jobs.where((j) => bookingGroup(j) == BookingGroup.open).toList();
      expect(open.length, greaterThanOrEqualTo(2));
      await t.pumpWidget(_app(CustomerBookingsTab(jobs: jobs, failed: false, onReload: () async {}, onOpenJob: (_) {}, onPost: () {})));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byType(BookingCard), findsNWidgets(open.length));
      // a word that matches nothing
      await t.enterText(find.byKey(const ValueKey('bookingSearch')), 'zzzzqq');
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byType(BookingCard), findsNothing);
      expect(find.text(l.imp1NoMatch), findsOneWidget);
      await t.tap(find.text(l.imp1ClearFilters).last);
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byType(BookingCard), findsNWidgets(open.length));
      // search by a locality of the first open job
      final loc = open.first['locality'] as String;
      final expected = open.where((j) => '${j['locality']} ${j['city']} ${j['address']}'.toLowerCase().contains(loc.toLowerCase())).length;
      await t.enterText(find.byKey(const ValueKey('bookingSearch')), loc.toLowerCase());
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byType(BookingCard), findsNWidgets(expected));
      // status chip: nothing is cancelled among the open jobs
      await t.enterText(find.byKey(const ValueKey('bookingSearch')), '');
      await t.ensureVisible(find.byKey(const ValueKey('fCancelled')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('fCancelled')));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byType(BookingCard), findsNothing);
      await t.tap(find.byKey(const ValueKey('fCancelled'))); // off again
      await t.pump(const Duration(milliseconds: 300));
      // trade chip
      final trade = ((open.first['trades'] as List).first) as String;
      // the chip row is a lazy horizontal list: scroll it until this trade's chip is built
      await t.scrollUntilVisible(find.byKey(ValueKey('fTrade$trade')), 200,
          scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.right).first);
      await t.ensureVisible(find.byKey(ValueKey('fTrade$trade')));
      await t.pump();
      await t.tap(find.byKey(ValueKey('fTrade$trade')));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byType(BookingCard), findsNWidgets(open.where((j) => (j['trades'] as List).contains(trade)).length));
      await t.pumpWidget(const SizedBox());
    });
  });

  group('compare quotes', () {
    testWidgets('2-3 workers side by side on a 320 dp phone; the lowest price is highlighted; Accept returns the quote', (t) async {
      t.view.physicalSize = const Size(960, 1920);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      await t.runAsync(() => signInAs(_neha));
      final job = (await t.runAsync(() => api.customerJob('j2')))!;
      final bids = (job['bids'] as List).cast<Json>().where((b) => b['status'] == 'pending').toList();
      expect(bids.length, 3);
      Json? picked;
      await t.pumpWidget(_app(Builder(
          builder: (c) => Scaffold(
                body: Center(
                    child: FilledButton(
                        key: const ValueKey('open'),
                        onPressed: () async => picked = await Navigator.of(c).push<Json>(MaterialPageRoute(builder: (_) => CompareQuotesScreen(bids: bids))),
                        child: const Text('go'))),
              ))));
      await t.tap(find.byKey(const ValueKey('open')));
      await t.pumpAndSettle();
      final l = await L.delegate.load(const Locale('en'));
      expect(find.text(l.imp1Compare), findsOneWidget);
      expect(find.byKey(const ValueKey('cmpTable')), findsOneWidget);
      for (final b in bids) {
        expect(find.byKey(ValueKey('cmpPick${b['id']}')), findsOneWidget);
      }
      // dropping one leaves two (never fewer)
      await t.tap(find.byKey(ValueKey('cmpPick${bids.last['id']}')));
      await t.pump();
      await t.tap(find.byKey(ValueKey('cmpPick${bids.first['id']}')));
      await t.pump();
      final firstPicked = bids.where((b) => b['id'] != bids.last['id']).toList();
      expect(find.byKey(ValueKey('cmpAccept${firstPicked.first['id']}')), findsOneWidget);
      expect(find.byKey(ValueKey('cmpAccept${firstPicked.last['id']}')), findsOneWidget);
      final accept = find.byKey(ValueKey('cmpAccept${firstPicked.last['id']}'));
      await t.ensureVisible(accept); // below the fold on a 320 x 640 phone
      await t.pumpAndSettle();
      await t.tap(accept);
      await t.pumpAndSettle();
      expect(picked?['id'], firstPicked.last['id']);
    });
  });
}

Future<void> _until(bool Function() ok, {Duration limit = const Duration(seconds: 8)}) async {
  final end = DateTime.now().add(limit);
  while (!ok() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  expect(ok(), true, reason: 'timed out');
}

/// A screen with some state, to prove the banner does not rebuild it away.
class _Probe extends StatefulWidget {
  const _Probe({super.key});
  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  bool marked = false;
  void mark() => marked = true;
  @override
  Widget build(BuildContext context) => const SizedBox();
}
