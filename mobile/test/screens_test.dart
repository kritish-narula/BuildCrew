import 'dart:io';
import 'package:buildcrew/core/demo_api.dart';
import 'package:buildcrew/core/imp2_logic.dart';
import 'package:buildcrew/core/feed_logic.dart';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buildcrew/core/api.dart';
import 'package:buildcrew/core/app_state.dart';
import 'package:buildcrew/core/connectivity.dart';
import 'package:buildcrew/core/outbox.dart';
import 'package:buildcrew/core/sync.dart';
import 'package:buildcrew/core/theme.dart';
import 'package:buildcrew/core/updater.dart';
import 'package:buildcrew/features/auth/auth_screens.dart';
import 'package:buildcrew/features/common/chat.dart';
import 'package:buildcrew/features/common/help.dart';
import 'package:buildcrew/features/common/update_ui.dart';
import 'package:buildcrew/features/common/invite_screen.dart';
import 'package:buildcrew/features/common/notification_prefs.dart';
import 'package:buildcrew/features/customer/business_details.dart';
import 'package:buildcrew/features/customer/compare_quotes.dart';
import 'package:buildcrew/features/customer/edit_job.dart';
import 'package:buildcrew/features/customer/customer_job.dart';
import 'package:buildcrew/features/customer/customer_shell.dart';
import 'package:buildcrew/features/customer/finding_worker.dart';
import 'package:buildcrew/features/customer/payment.dart';
import 'package:buildcrew/features/customer/fee_wallet.dart';
import 'package:buildcrew/features/worker/insurance_screen.dart';
import 'package:buildcrew/widgets/money_widgets.dart';
import 'package:buildcrew/widgets/pay3_widgets.dart';
import 'package:buildcrew/widgets/refix_widgets.dart';
import 'package:buildcrew/widgets/wk5_widgets.dart';
import 'package:buildcrew/features/worker/payments_screen.dart';
import 'package:buildcrew/features/customer/team_job.dart';
import 'package:buildcrew/core/routing.dart';
import 'package:buildcrew/features/customer/post_job.dart';
import 'package:buildcrew/features/customer/workers.dart';
import 'package:buildcrew/features/onboarding/onboarding.dart';
import 'package:buildcrew/features/onboarding/walkthrough.dart';
import 'package:buildcrew/features/worker/assignment_screen.dart';
import 'package:buildcrew/features/worker/availability_screen.dart';
import 'package:buildcrew/features/worker/job_detail.dart';
import 'package:buildcrew/features/worker/kyc_screens.dart';
import 'package:buildcrew/features/worker/worker_shell.dart';
import 'package:buildcrew/l10n/gen/app_localizations.dart';
import 'package:buildcrew/widgets/ai_widgets.dart';
import 'package:buildcrew/widgets/design_widgets.dart';
import 'package:buildcrew/widgets/imp1_widgets.dart';
import 'package:buildcrew/widgets/media.dart';
import 'package:buildcrew/widgets/trust_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Screenshot + layout-overflow test for the key screens.
///
///  * Every screen is pumped at phone sizes (360x800 @2x and 320x640 @3x) in English and Hindi
///    with the REAL Mukta font and Material icons so the PNGs are readable.
///  * PNGs go to `test/screens_out/<screen>_<locale>_<width>.png` (CI publishes them).
///  * A failure on one screen never hides the others: errors are collected per screen, and the
///    test fails at the end with the full list. RenderFlex overflows always fail the test.
///
/// Personas: ONE AppState/DemoApi (the demo "database" is cached per instance) and the signed-in
/// user is switched with `AppState.switchAccount` exactly like the in-app demo helper.
const _anil = '9100000002'; // contractor: team sites t1 (running, 5/7 filled) and t2 (hiring)
const _priya = '9100000001'; // customer: open job j1, assigned j3 (paid), bidding j6
const _neha = '9100000003'; // customer: j2 with 3 quotes (one below min wage), j5 awaiting rating
const _ramesh = '9200000001'; // mason: in-progress job a4, earnings history
const _harpreet = '9200000007'; // carpenter hired on j3
const _selvam = '9200000009'; // painter, completed job a5
const _imran = '9200000003'; // plumber: same-day payout today, police-verified, hired again by Priya
const _gopal = '9200000004'; // plumber: no police request yet (verification step)
const _venkat = '9200000005'; // electrician: sees Neha's j2 (a customer who cancelled her last 3 hires)

late AppState state;
final Map<String, String> _secure = {};

class _Screen {
  _Screen(this.name, this.phone, this.build, {this.prepare, this.act, this.scrollBottom = false, this.afterScroll, this.cleanup});
  final String name;
  final String? phone;
  final Widget Function() build;
  final Future<void> Function()? prepare; // real-time data set-up (runs outside fake time)
  final Future<void> Function(WidgetTester)? act; // taps before the first capture
  final bool scrollBottom; // also capture `<name>_bottom` after scrolling to the end
  final Future<void> Function(WidgetTester)? afterScroll;
  final void Function()? cleanup;
}

// ------------------------------------------------------------------ environment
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
  // Plugins the screens touch only on interaction, but their constructors may ping the channel.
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

String? _flutterRoot() {
  final env = Platform.environment['FLUTTER_ROOT'];
  if (env != null && env.isNotEmpty) return env;
  final exe = Platform.resolvedExecutable; // <root>/bin/cache/artifacts/engine/<os>/flutter_tester
  final i = exe.indexOf('/bin/cache/');
  return i > 0 ? exe.substring(0, i) : null;
}

Future<void> _loadFont(String family, List<String> paths) async {
  final loader = FontLoader(family);
  var any = false;
  for (final p in paths) {
    final f = File(p);
    if (!f.existsSync()) continue;
    final bytes = f.readAsBytesSync();
    loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    any = true;
  }
  if (any) await loader.load();
}

Future<void> _loadFonts() async {
  await _loadFont('Mukta', [
    for (final w in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold']) 'assets/fonts/Mukta-$w.ttf',
  ]);
  final root = _flutterRoot();
  if (root == null) {
    debugPrint('screens_test: FLUTTER_ROOT unknown, icons will render as boxes');
    return;
  }
  await _loadFont('MaterialIcons', ['$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf']);
}

// ------------------------------------------------------------------ harness
Widget _harness(Key key, String lang, Widget home, {double textScale = 1.0}) => RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        locale: Locale(lang),
        supportedLocales: L.supportedLocales,
        localizationsDelegates: const [
          L.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        // Large system font: the REAL phone setting is a TextScaler on MediaQuery.
        builder: textScale == 1.0
            ? null
            : (c, child) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(textScale)), child: child!),
        home: home,
      ),
    );

Future<T?> _real<T>(WidgetTester t, Future<T> Function() f) => t.runAsync<T>(f);

Future<void> _pumpFor(WidgetTester t, int ms) async {
  for (var i = 0; i < ms ~/ 250; i++) {
    await t.pump(const Duration(milliseconds: 250));
  }
}

Future<void> _capture(WidgetTester t, GlobalKey key, String path) async {
  await t.runAsync(() async {
    final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    final f = File(path);
    f.parent.createSync(recursive: true);
    await f.writeAsBytes(data!.buffer.asUint8List());
  });
}

Finder _navIcon(IconData icon) => find.descendant(of: find.byType(NavigationBar), matching: find.byIcon(icon));
Finder _mainScrollable() => find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);

Future<void> _tap(WidgetTester t, Finder f) async {
  await t.tap(f.first, warnIfMissed: false);
  await _pumpFor(t, 1500);
}

/// Taps something that may sit below the fold of a lazy list (the worker home now starts with the "Paisa mila?" card and
/// the bonus banner): scrolls it into view first.
Future<void> _tapScrolled(WidgetTester t, Finder f) async {
  await t.scrollUntilVisible(f, 300, maxScrolls: 30, scrollable: _mainScrollable().first);
  await t.pump(const Duration(milliseconds: 100));
  await _tap(t, f);
}

// ------------------------------------------------------------------ error collection
class _Report {
  final overflows = <String, Set<String>>{};
  final others = <String, Set<String>>{};
  final failed = <String, String>{};
  final ignored = <String, int>{};
  var current = '-';

  static const _envLimits = [
    'MissingPluginException', 'NetworkImageLoadException', 'HttpException', 'SocketException', 'Failed host lookup',
    'HTTP request failed', 'PlatformException', 'ClientException',
  ];

  void add(FlutterErrorDetails d) {
    final text = d.exceptionAsString();
    final deep = d.toString();
    if (_envLimits.any(text.contains)) {
      ignored[current] = (ignored[current] ?? 0) + 1;
      return;
    }
    final widget = RegExp(r'error-causing widget was:\s*\n\s*(.*)').firstMatch(deep)?.group(1) ?? '';
    final loc = RegExp(r'(lib/[\w/]+\.dart:\d+)').firstMatch(deep)?.group(1) ?? '';
    final line = text.split('\n').first;
    final entry = '$line ${widget.isEmpty ? '' : '[$widget]'} ${loc.isEmpty ? '' : '($loc)'}'.trim();
    final bucket = text.contains('overflowed') ? overflows : others;
    bucket.putIfAbsent(current, () => <String>{}).add(entry);
  }

  bool get hasFailures => overflows.isNotEmpty || others.isNotEmpty || failed.isNotEmpty;

  String render(String title) {
    final b = StringBuffer('\n===== $title =====\n');
    void section(String head, Map<String, Iterable<String>> m) {
      if (m.isEmpty) return;
      b.writeln('$head (${m.length} screens)');
      m.forEach((k, v) {
        for (final e in v) {
          b.writeln('  - $k: $e');
        }
      });
    }

    section('RENDER OVERFLOW', overflows);
    section('OTHER FLUTTER ERRORS', others);
    section('SCREEN COULD NOT BE CAPTURED', {for (final e in failed.entries) e.key: [e.value]});
    if (ignored.isNotEmpty) b.writeln('(ignored ${ignored.values.fold<int>(0, (a, c) => a + c)} network/plugin errors in test environment)');
    return b.toString();
  }
}

Future<void> _runScreens(WidgetTester t, List<_Screen> screens, String lang, double w, double h, double dpr, {double textScale = 1.0}) async {
  t.view.physicalSize = Size(w * dpr, h * dpr);
  t.view.devicePixelRatio = dpr;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  _installMocks();

  final report = _Report();
  final previous = FlutterError.onError;
  FlutterError.onError = report.add;
  try {
    await _real(t, () => state.setLanguage(lang));
    for (final s in screens) {
      report.current = s.name;
      final key = GlobalKey();
      final file = 'test/screens_out/${s.name}_${lang}_${w.toInt()}${textScale == 1.0 ? '' : '_x${(textScale * 10).round()}'}.png';
      try {
        if (s.phone != null && state.user?.phone != s.phone) await _real(t, () => state.switchAccount(s.phone!));
        if (s.prepare != null) await _real(t, s.prepare!);
        await t.pumpWidget(_harness(key, lang, s.build(), textScale: textScale));
        await _pumpFor(t, 3000);
        if (s.act != null) {
          await s.act!(t);
          await _pumpFor(t, 1000);
        }
        await _capture(t, key, file);
        if (s.scrollBottom) {
          final sc = _mainScrollable();
          if (sc.evaluate().isNotEmpty) {
            await t.drag(sc.first, const Offset(0, -5000), warnIfMissed: false);
            await _pumpFor(t, 500);
            if (s.afterScroll != null) {
              await s.afterScroll!(t);
              await _pumpFor(t, 500);
            }
            await _capture(t, key, file.replaceFirst('.png', '_bottom.png'));
          }
        }
      } catch (e, st) {
        report.failed[s.name] = '$e\n${st.toString().split('\n').take(3).join('\n')}';
      } finally {
        s.cleanup?.call();
        // dispose the screen so its polling timers die, then let in-flight DemoApi lags finish
        try {
          await t.pumpWidget(const SizedBox());
          SyncService.current?.stop(); // switchAccount / sign-in restarts it
          await _pumpFor(t, 3000);
        } catch (_) {}
      }
    }
  } finally {
    FlutterError.onError = previous;
  }
  if (report.hasFailures) fail(report.render('${lang.toUpperCase()} ${w.toInt()}x${h.toInt()}${textScale == 1.0 ? '' : ' text x$textScale'}'));
}

// ------------------------------------------------------------------ screen catalogue
Json? _rateJob, _ratePrevAssign;
List<Json> _payments = [];

String? _findJobId;

/// A new open job for Priya (mason + carpenter). With [quoted] Ramesh (mason) and Harpreet (carpenter) have quoted on it.
/// Leaves Priya signed in. Quick enough that the demo's scripted quotes (15 s after posting) have not landed yet.
Future<String> _freshJob({required bool quoted}) async {
  await state.switchAccount(_priya);
  final d = DateTime.now().add(const Duration(days: 1));
  final day = '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  Json item(String trade, String text) => {
        'trade': trade, 'description_language': 'en', 'text_description': text,
        'photo_keys': ['photos/leak_1.jpg', 'photos/leak_2.jpg'], 'transcript': null, 'audio_key': null,
      };
  final id = (await state.api.createJob({
    'location_lat': 18.5074, 'location_lng': 73.8077, 'address_text': 'Plot 12, Kothrud, Pune', 'city': 'Pune', 'locality': 'Kothrud', 'start_date': day,
    'work_items': [
      item('mason', 'New compound wall in front of the plot, about 30 feet long. Material will be arranged by me.'),
      item('carpenter', 'Main door is loose and does not close properly. Please fix the hinges and the lock.'),
    ],
  }))['id'] as String;
  if (quoted) {
    await state.switchAccount(_ramesh);
    await state.api.placeBid(id, 4200, 'fw-r-$id');
    await state.switchAccount(_harpreet);
    await state.api.placeBid(id, 3900, 'fw-h-$id');
    await state.switchAccount(_priya);
  }
  return id;
}

Future<void> _asSend(String phone, String jobId, String to, String body) async {
  await state.switchAccount(phone);
  await state.api.sendChat(jobId, to, body);
}

List<_Screen> _coreScreens() => [
      _Screen('onboarding_language', null, () => LanguageScreen(state: state)),
      _Screen('onboarding_role', null, () => RoleScreen(state: state)),
      _Screen('login_phone', null, () => PhoneScreen(state: state)),
      _Screen('login_otp', null, () {
        state.pendingPhone = '9876543210';
        return OtpScreen(state: state);
      }),
      // ---- worker (Ramesh, mason)
      _Screen('worker_jobs', _ramesh, () => WorkerShell(state: state)),
      _Screen('worker_bids', _ramesh, () => WorkerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.receipt_long_outlined))),
      _Screen('worker_earnings', _ramesh, () => WorkerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.currency_rupee_rounded))),
      _Screen('worker_profile', _ramesh, () => WorkerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.person_outline_rounded))),
      _Screen('worker_job_detail', _ramesh, () => JobDetailScreen(state: state, jobId: 'j1'),
          scrollBottom: true, afterScroll: (t) async {
        final f = find.byType(TextField);
        if (f.evaluate().isNotEmpty) await t.enterText(f.first, '9000');
      }),
      _Screen('worker_my_work', _ramesh, () => AssignmentScreen(state: state, assignmentId: 'a4'), scrollBottom: true),
      _Screen('worker_my_work_completed', _selvam, () => AssignmentScreen(state: state, assignmentId: 'a5'), scrollBottom: true),
      // ---- customer (Priya)
      _Screen('customer_home', _priya, () => CustomerShell(state: state)),
      _Screen('customer_bookings_open', _priya, () => CustomerShell(state: state), act: (t) async {
        await _tap(t, _navIcon(Icons.assignment_outlined));
      }),
      _Screen('customer_bookings_ongoing', _priya, () => CustomerShell(state: state), act: (t) async {
        await _tap(t, _navIcon(Icons.assignment_outlined));
        await _tap(t, find.byType(Tab).at(1));
      }),
      _Screen('customer_bookings_past', _priya, () => CustomerShell(state: state), act: (t) async {
        await _tap(t, _navIcon(Icons.assignment_outlined));
        await _tap(t, find.byType(Tab).at(2));
      }),
      _Screen('customer_profile', _priya, () => CustomerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.person_outline_rounded)), scrollBottom: true),
      _Screen('customer_job_bids', _neha, () => CustomerJobScreen(state: state, jobId: 'j2'), scrollBottom: true),
      _Screen('customer_job_tracking', _priya, () => CustomerJobScreen(state: state, jobId: 'j3'), scrollBottom: true, prepare: () async {
        await state.switchAccount(_harpreet);
        final a = (await state.api.assignments()).firstWhere((x) => (x['job'] as Json)['id'] == 'j3');
        await state.api.startJourney(a['id'] as String, null, null); // restart the demo journey: marker ~2.8 km away
        await state.switchAccount(_priya);
      }),
      _Screen('payment', _priya, () => PaymentScreen(state: state, jobId: 'j6', workerName: 'Imran Shaikh', price: 3500, fee: 30), scrollBottom: true),
      _Screen('rate_worker', _neha, () => RateWorkerScreen(state: state, job: _rateJob!, a: _ratePrevAssign!), scrollBottom: true, prepare: () async {
        _rateJob = await state.api.customerJob('j5');
        _ratePrevAssign = _rateJob!['assignment'] as Json;
      }),
      _Screen('payment_success', _priya, () => PaymentSuccessScreen(payment: _payments.first, workerName: 'Harpreet Singh'), prepare: () async {
        _payments = await state.api.payments();
      }),
      _Screen('receipt', _priya, () => ReceiptScreen(payment: _payments.first, workerName: 'Harpreet Singh', trades: const ['carpenter']),
          scrollBottom: true, prepare: () async {
        _payments = await state.api.payments();
      }),
      _Screen('chat_customer', _priya, () => ChatScreen(state: state, jobId: 'j3', withUser: 'w7', title: 'Harpreet Singh')),
      _Screen('chat_worker', _harpreet, () => ChatScreen(state: state, jobId: 'j3', withUser: 'c1', title: 'Priya Sharma')),
      // a fresh unread message every run, so the inbox always shows the badge
      _Screen('messages_inbox_customer', _priya, () => ChatInboxScreen(state: state), prepare: () async {
        await _asSend(_harpreet, 'j3', 'c1', 'Kuch aur chahiye to bata dena.');
        await state.switchAccount(_priya);
      }),
      _Screen('messages_inbox_worker', _harpreet, () => ChatInboxScreen(state: state), prepare: () async {
        await _asSend(_priya, 'j3', 'w7', 'Theek hai, dhanyavaad.');
        await state.switchAccount(_harpreet);
      }),
    ];

String? _refixJobId;
Json? _rebook;

/// Restarts the demo journey of Harpreet's hire on j3 so the customer can share the live trip / sees the start code.
Future<void> _restartJ3Journey() async {
  await state.switchAccount(_harpreet);
  final a = (await state.api.assignments()).firstWhere((x) => (x['job'] as Json)['id'] == 'j3');
  await state.api.startJourney(a['id'] as String, null, null);
  await state.switchAccount(_priya);
}

List<_Screen> _trustScreens() => [
      // ---- trust & worker features
      _Screen('customer_start_code', _priya, () => CustomerJobScreen(state: state, jobId: 'j3'), scrollBottom: true, prepare: _restartJ3Journey),
      _Screen('worker_checkin_code', _harpreet, () => Builder(builder: (ctx) => Scaffold(body: Center(child: FilledButton(
          onPressed: () => showStartCodeSheet(ctx, submit: (c) async {}), child: const Text('code'))))),
          act: (t) => _tap(t, find.byType(FilledButton))),
      _Screen('customer_share_trip', _priya, () => Builder(builder: (ctx) => Scaffold(body: Center(child: FilledButton(
          onPressed: () => showShareTripSheet(ctx, state.api, 'j3'), child: const Text('share'))))),
          prepare: _restartJ3Journey, act: (t) => _tap(t, find.byType(FilledButton))),
      _Screen('worker_police_verification', _gopal, () => WorkerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.person_outline_rounded)), scrollBottom: true),
      _Screen('customer_warranty', _priya, () => CustomerJobScreen(state: state, jobId: 'jw'), scrollBottom: true),
      _Screen('customer_refix_job', _priya, () => CustomerJobScreen(state: state, jobId: _refixJobId ?? 'jw'), scrollBottom: true, prepare: () async {
        try {
          await state.api.requestRefix('jw', reason: 'Tap joint is dripping again', photos: const ['photos/leak_1.jpg']);
        } catch (_) {} // already asked in an earlier language run
        final rows = await state.api.customerJobs();
        _refixJobId = rows.cast<Json>().firstWhere((j) => j['refix'] == true, orElse: () => {'id': 'jw'})['id'] as String;
      }),
      _Screen('worker_earnings_paid_today', _imran, () => WorkerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.currency_rupee_rounded)), scrollBottom: true),
      _Screen('worker_level_card', _ramesh, () => WorkerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.person_outline_rounded)), scrollBottom: true),
      _Screen('customer_hire_again_post_job', _priya, () => PostJobScreen(state: state, prefill: _rebook), scrollBottom: true, prepare: () async {
        _rebook = await state.api.rebookDraft(workerId: 'w3');
      }),
      _Screen('worker_direct_request', _ramesh, () => WorkerShell(state: state)),
      ..._postScreens(),
    ];

/// Post a job (trade first, then its jobs) and "Finding your worker": run at 360 and 320 dp, and at 1.3x text.
List<_Screen> _postScreens() => [
      // ---- post a job step 1: trade first, then that trade's jobs (+ "Other work"); several trades = one group per trade
      _Screen('customer_post_job_carpenter', _priya, () => PostJobScreen(state: state), act: (t) => _tap(t, find.byKey(const ValueKey('tradecarpenter'))), scrollBottom: true),
      _Screen('customer_post_job_two_trades', _priya, () => PostJobScreen(state: state), act: (t) async {
        await _tap(t, find.byKey(const ValueKey('tradecarpenter')));
        await _tap(t, find.byKey(const ValueKey('tradeelectrician')));
        for (final k in const ['tplCupboard', 'tplOther_electrician']) {
          await t.ensureVisible(find.byKey(ValueKey(k))); // the second group is below the fold
          await _pumpFor(t, 250);
          await _tap(t, find.byKey(ValueKey(k)));
        }
      }, scrollBottom: true),
      // ---- "Finding your worker": nobody has quoted yet / two quotes are in; and the live card on Home
      _Screen('customer_finding_worker_0', _priya, () => FindingWorkerScreen(state: state, jobId: _findJobId ?? 'j1', notified: 3), prepare: () async {
        _findJobId = await _freshJob(quoted: false);
      }, scrollBottom: true),
      _Screen('customer_finding_worker_2', _priya, () => FindingWorkerScreen(state: state, jobId: _findJobId ?? 'j1', notified: 3), prepare: () async {
        _findJobId = await _freshJob(quoted: true);
      }, scrollBottom: true),
      _Screen('customer_home_finding', _priya, () => CustomerShell(state: state), prepare: () async {
        _findJobId = await _freshJob(quoted: true);
      }, scrollBottom: true),
    ];

List<_Screen> _extraScreens(String lang) => [
      _Screen('update_sheet', _priya, () => Builder(builder: (ctx) => Scaffold(body: Center(child: FilledButton(onPressed: () => showUpdateSheet(ctx, lang), child: const Text('update'))))),
          prepare: () async {
        Updater.instance.available = UpdateInfo(
          versionName: '0.5.0',
          versionCode: 501,
          url: 'https://example.invalid/BuildCrew.apk',
          sha256: 'ab',
          sizeBytes: 21 * 1024 * 1024,
          notes: {'en': '- Faster job feed\n- Chat fixes', 'hi': '- तेज़ जॉब फ़ीड\n- चैट में सुधार'},
          required: false,
        );
      }, act: (t) => _tap(t, find.byType(FilledButton)), cleanup: () => Updater.instance.available = null),
      _Screen('customer_post_job', _priya, () => PostJobScreen(state: state), scrollBottom: true),
      _Screen('customer_browse_workers', _priya, () => BrowseWorkersScreen(state: state)),
      _Screen('customer_worker_profile', _priya, () => WorkerProfileScreen(state: state, workerId: 'w5'), scrollBottom: true),
      _Screen('customer_payments', _priya, () => PaymentsScreen(state: state)),
      _Screen('customer_messages_tab', _priya, () => CustomerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.chat_bubble_outline_rounded))),
      _Screen('worker_labour_card', _ramesh, () => LabourCardScreen(state: state), scrollBottom: true),
      _Screen('worker_kyc_level1', _selvam, () => KycLevel1Screen(state: state), scrollBottom: true),
      // ---- contractor team hiring, scheduling and post-job rules
      _Screen('contractor_home', _anil, () => CustomerShell(state: state), scrollBottom: true),
      _Screen('contractor_team_tab', _anil, () => CustomerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.groups_outlined)), scrollBottom: true),
      _Screen('contractor_team_post', _anil, () => PostJobScreen(state: state, team: true), act: (t) => _tap(t, find.byType(InkWell))),
      _Screen('contractor_team_post_picked', _anil, () => PostJobScreen(state: state, team: true), act: (t) => _tap(t, find.byIcon(Icons.add_circle_outline_rounded).first)),
      _Screen('contractor_team_roster', _anil, () => TeamJobScreen(state: state, jobId: 't1'), scrollBottom: true),
      _Screen('contractor_team_hiring', _anil, () => TeamJobScreen(state: state, jobId: 't2'), scrollBottom: true),
      _Screen('worker_feed_team_job', _selvam, () => WorkerShell(state: state), scrollBottom: true),
      _Screen('customer_scheduled_cards', _priya, () => CustomerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.assignment_outlined))),
      _Screen('customer_post_job_rules', _priya, () => PostJobScreen(state: state), act: (t) async {
        await _tap(t, find.byKey(const ValueKey('trademason'))); // trade first ...
        await _tap(t, find.byKey(const ValueKey('tplCompoundWall'))); // ... then one of its common jobs
        await _tap(t, find.byType(FilledButton)); // Continue -> work step
        final f = find.byType(TextField);
        if (f.evaluate().isNotEmpty) await t.enterText(f.first, 'Kitchen tap is leaking badly'); // short: counter + reason
        await _pumpFor(t, 600);
      }, scrollBottom: true),
      // ---- customer UX: starter text from a template, the "See an example" sheet, and a job that waits for the rating
      _Screen('customer_post_example', _priya, () => PostJobScreen(state: state), act: (t) async {
        await _tap(t, find.byKey(const ValueKey('tradeplumber')));
        await _tap(t, find.byKey(const ValueKey('tplTapLeak'))); // a common job -> describe step with the starter text
        await _tap(t, find.byType(FilledButton)); // Continue
        await _tap(t, find.byKey(const ValueKey('seeExample')));
      }),
      _Screen('customer_job_rating_due', _neha, () => CustomerJobScreen(state: state, jobId: 'j5'), scrollBottom: true),
    ];

/// Worker, onboarding, auth, profile and help screens: must work with big system fonts.
List<_Screen> _largeFontWorkerScreens() => [
      _Screen('onboarding_language', null, () => LanguageScreen(state: state)),
      _Screen('onboarding_role', null, () => RoleScreen(state: state)),
      _Screen('login_phone', null, () => PhoneScreen(state: state)),
      _Screen('login_otp', null, () {
        state.pendingPhone = '9876543210';
        return OtpScreen(state: state);
      }),
      _Screen('worker_jobs', _ramesh, () => WorkerShell(state: state), scrollBottom: true),
      _Screen('worker_todo', _ramesh, () => WorkerTodoScreen(state: state)),
      _Screen('worker_bids', _ramesh, () => WorkerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.receipt_long_outlined)), scrollBottom: true),
      _Screen('worker_earnings', _ramesh, () => WorkerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.currency_rupee_rounded)), scrollBottom: true),
      _Screen('worker_profile', _ramesh, () => WorkerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.person_outline_rounded)), scrollBottom: true),
      _Screen('worker_job_detail', _ramesh, () => JobDetailScreen(state: state, jobId: 'j1'), scrollBottom: true),
      _Screen('worker_my_work', _ramesh, () => AssignmentScreen(state: state, assignmentId: 'a4'), scrollBottom: true),
      _Screen('worker_my_work_completed', _selvam, () => AssignmentScreen(state: state, assignmentId: 'a5'), scrollBottom: true),
      _Screen('worker_labour_card', _ramesh, () => LabourCardScreen(state: state), scrollBottom: true),
      _Screen('worker_kyc_level1', _selvam, () => KycLevel1Screen(state: state), scrollBottom: true),
      _Screen('help_worker', _ramesh, () => HelpScreen(state: state), scrollBottom: true),
      _Screen('help_customer', _priya, () => HelpScreen(state: state), scrollBottom: true),
      _Screen('help_report', _ramesh, () => ReportProblemScreen(state: state)),
    ];

/// Customer-side key screens at the same large font (failures here belong to the customer engineer).
List<_Screen> _largeFontCustomerScreens() => [
      for (final n in const [
        'customer_home', 'customer_bookings_open', 'customer_profile', 'customer_job_bids', 'customer_job_tracking', 'payment',
        'rate_worker', 'receipt', 'chat_customer', 'chat_worker',
      ])
        _coreScreens().firstWhere((s) => s.name == n),
      ..._extraScreens('en').where((s) => const ['customer_post_job', 'customer_browse_workers', 'customer_worker_profile', 'customer_payments'].contains(s.name)),
      ..._postScreens(),
    ];

// ------------------------------------------------------------------ feat1: instant estimate, urgent jobs, customer chip
String? _urgentId;

/// Priya posts an URGENT mason job near Kothrud; with [quoted] Ramesh quotes on it. Leaves [then] signed in (default: Priya).
Future<String> _postUrgent({bool quoted = false, String then = _priya}) async {
  await state.switchAccount(_priya);
  final d = DateTime.now();
  final day = '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  final id = (await state.api.createJob({
    'location_lat': 18.5074, 'location_lng': 73.8077, 'address_text': 'Plot 12, Kothrud, Pune', 'city': 'Pune', 'locality': 'Kothrud', 'start_date': day,
    'scheduled_for': d.toUtc().toIso8601String(), 'time_slot': null, 'urgent': true,
    'work_items': [
      {'trade': 'mason', 'description_language': 'en', 'text_description': 'Compound wall corner has collapsed, about 12 ft needs rebuilding today.',
        'photo_keys': ['photos/leak_1.jpg', 'photos/leak_2.jpg'], 'transcript': null, 'audio_key': null},
    ],
  }))['id'] as String;
  if (quoted) {
    await state.switchAccount(_ramesh);
    await state.api.placeBid(id, 3100, 'f1-r-$id');
  }
  await state.switchAccount(then);
  return id;
}

Future<void> _toggleUrgent(WidgetTester t, {required bool on}) async {
  final toggle = find.byKey(const ValueKey('urgentToggle'));
  // the where-step ListView builds lazily below the map: scroll until the switch exists
  for (var i = 0; i < 12 && toggle.evaluate().isEmpty; i++) {
    await t.drag(find.byType(Scrollable).last, const Offset(0, -300), warnIfMissed: false);
    await _pumpFor(t, 200);
  }
  if (toggle.evaluate().isEmpty) return; // tiny screens: capture what is visible
  await t.ensureVisible(toggle);
  await _pumpFor(t, 250);
  if (on) await _tap(t, find.descendant(of: toggle, matching: find.byType(Switch)));
}

List<_Screen> _feat1Screens() => [
      // ---- describe step (no price guess any more: workers send their own price)
      _Screen('f1_post_describe', _priya, () => PostJobScreen(state: state), act: (t) async {
        await _tap(t, find.byKey(const ValueKey('tradepainter')));
        await _tap(t, find.byKey(const ValueKey('tplWallPaint')));
        await _tap(t, find.byType(FilledButton)); // Continue -> describe step
        await _pumpFor(t, 500);
      }),
      // ---- urgent toggle on the schedule step (off / on)
      _Screen('f1_post_urgent_off', _priya, () => PostJobScreen(state: state, initialStep: 2), act: (t) => _toggleUrgent(t, on: false)),
      _Screen('f1_post_urgent_on', _priya, () => PostJobScreen(state: state, initialStep: 2), act: (t) => _toggleUrgent(t, on: true)),
      // ---- worker feed: a just-posted urgent job (newest, so first) with the red badge; customer chips; a risky customer
      _Screen('f1_worker_feed_urgent', _ramesh, () => WorkerShell(state: state), prepare: () async {
        _urgentId = await _postUrgent(quoted: false, then: _ramesh);
      }, scrollBottom: true),
      _Screen('f1_worker_feed_risky_customer', _venkat, () => WorkerShell(state: state), scrollBottom: true),
      _Screen('f1_worker_job_urgent', _ramesh, () => JobDetailScreen(state: state, jobId: _urgentId ?? 'j1'), prepare: () async {
        _urgentId = await _postUrgent(quoted: true, then: _ramesh);
      }, scrollBottom: true),
      _Screen('f1_worker_job_risky_customer', _venkat, () => JobDetailScreen(state: state, jobId: 'j2'), scrollBottom: true),
      // ---- customer: finding screen with "How you pay", urgent countdown, quote expiry, lapsed banner, payment with the urgent fee
      _Screen('f1_finding_quotes', _priya, () => FindingWorkerScreen(state: state, jobId: _findJobId ?? 'j1', notified: 3), prepare: () async {
        _findJobId = await _freshJob(quoted: true);
      }, scrollBottom: true),
      _Screen('f1_finding_urgent', _priya, () => FindingWorkerScreen(state: state, jobId: _urgentId ?? 'j1', notified: 2), prepare: () async {
        _urgentId = await _postUrgent(quoted: true);
      }, scrollBottom: true),
      _Screen('f1_customer_job_urgent', _priya, () => CustomerJobScreen(state: state, jobId: _urgentId ?? 'j1'), prepare: () async {
        _urgentId = await _postUrgent(quoted: true);
      }, scrollBottom: true),
      _Screen('f1_customer_job_urgent_lapsed', _priya, () => CustomerJobScreen(state: state, jobId: _urgentId ?? 'j1'), prepare: () async {
        _urgentId = await _postUrgent(quoted: true);
        await state.api.demoSkipTime(_urgentId!, const Duration(hours: 2, minutes: 5));
      }, scrollBottom: true),
      _Screen('f1_payment_urgent', _priya, () => PaymentScreen(state: state, jobId: 'j6', workerName: 'Imran Shaikh', price: 3500, fee: 30, urgentFee: 49), scrollBottom: true),
    ];

// ------------------------------------------------------------------ AI job summary
/// Review step card ("Workers will see" + Edit), the worker's summary card (job detail + feed card), the customer's card with "Edit summary".
List<_Screen> _aiScreens() => [
      _Screen('ai_review_card', _priya, () => _reviewHost(), scrollBottom: true),
      _Screen('ai_review_card_edit', _priya, () => _reviewHost(), act: (t) => _tap(t, find.byKey(const ValueKey('aiEditBtn'))), scrollBottom: true),
      _Screen('ai_worker_job_detail', _ramesh, () => JobDetailScreen(state: state, jobId: 'j1')),
      _Screen('ai_worker_job_detail_two_works', _venkat, () => JobDetailScreen(state: state, jobId: 'j2')),
      _Screen('ai_worker_feed_card', _imran, () => WorkerShell(state: state)),
      _Screen('ai_customer_job_summary', _priya, () => CustomerJobScreen(state: state, jobId: 'j1')),
    ];

Widget _reviewHost() => Scaffold(
      appBar: AppBar(title: const Text('Review')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        AiReviewCard(
          api: state.api,
          trade: 'plumber',
          text: 'bathroom ka nal tapak raha hai, neeche wala pipe bhi badalna hai. Ek point ka kaam hai, do din mein ho jayega.',
          lang: 'hi',
          uiLang: state.language ?? 'hi',
          onOverride: (_) {},
        ),
      ]),
    );

// ------------------------------------------------------------------ availability calendar, invite & earn, GST bills
// ------------------------------------------------------------------ imp1: edit job, offline banner, prefs, bookings search, compare
Json? _editJob, _cmpJob;

List<_Screen> _imp1Screens() => [
      _Screen('i1_edit_job', _priya, () => EditJobScreen(state: state, job: _editJob!), prepare: () async {
        final id = await _freshJob(quoted: true);
        _editJob = await state.api.customerJob(id);
      }, scrollBottom: true),
      _Screen('i1_offline_banner', _priya, () => ConnectivityBanner(child: CustomerShell(state: state)), prepare: () async {
        ConnectivityMonitor.instance.autoProbe = false;
        ConnectivityMonitor.instance.reset();
      }, act: (t) async {
        ConnectivityMonitor.instance.reportFailure(strong: true);
        await _pumpFor(t, 500);
      }, cleanup: () {
        ConnectivityMonitor.instance.reset();
        ConnectivityMonitor.instance.autoProbe = true;
      }),
      _Screen('i1_notification_prefs', _priya, () => NotificationPrefsScreen(state: state), scrollBottom: true),
      _Screen('i1_bookings_search', _priya, () => CustomerShell(state: state), act: (t) async {
        await _tap(t, _navIcon(Icons.assignment_outlined));
        final f = find.byKey(const ValueKey('bookingSearch'));
        if (f.evaluate().isNotEmpty) await t.enterText(f, 'wall');
        await _pumpFor(t, 500);
      }),
      _Screen('i1_compare_quotes', _neha, () => CompareQuotesScreen(bids: [for (final b in (_cmpJob!['bids'] as List).cast<Json>()) b]), prepare: () async {
        await state.switchAccount(_neha);
        _cmpJob = await state.api.customerJob('j2');
      }, scrollBottom: true),
    ];

Json? _f2Payment;

// ------------------------------------------------------------------ money v2 (fixed JSON: the same shapes the server / DemoApi send)
const Json _mPayOffer = {
  'labour_inr': 1000, 'base_fee_inr': 50, 'offer_code': 'first_booking', 'offer_discount_inr': 50, 'fee_gst_inr': 0, 'labour_gst_inr': 0,
  'urgent_fee_inr': 0, 'referral_discount_inr': 0, 'card_charge_inr': 0, 'upi_total_inr': 1000, 'card_charge_if_card_inr': 20,
  'amount_inr': 1000, 'worker_payout_inr': 1000, 'platform_fee_inr': 0, 'escrow_state': 'created',
};
const Json _mReceiptLabourGst = {
  'id': 'pm1', 'amount_inr': 1610.4, 'platform_fee_inr': 30, 'worker_payout_inr': 1500, 'refund_inr': 0, 'escrow_state': 'held',
  'released_at': null, 'urgent_fee_inr': 0, 'ref': 'BC-PM1', 'method': 'upi', 'referral_discount_inr': 0, 'paid_at': '2026-12-07T10:00:00',
  'labour_inr': 1500, 'days': 1, 'base_fee_inr': 30, 'offer_code': null, 'offer_discount_inr': 0, 'fee_gst_inr': 5.4, 'labour_gst_inr': 75,
  'labour_gst_pct': 5, 'card_charge_inr': 0, 'upi_total_inr': 1610.4, 'card_charge_if_card_inr': 32.21,
};
const Json _mWallet = {
  'balance_inr': 458.7, 'chips_inr': [500, 1000, 2000], 'min_inr': 100, 'max_inr': 50000, 'gst_rate_pct': 18, 'fees_paid_inr': 41.3,
  'items': [
    {'id': 't3', 'kind': 'day_fee', 'amount_inr': -5.9, 'fee_inr': 5, 'gst_inr': 0.9, 'offer_code': null, 'offer_inr': 0, 'day': '2026-12-07', 'status': 'done', 'at': '2026-12-07T09:10:00'},
    {'id': 't2', 'kind': 'hire_fee', 'amount_inr': -35.4, 'fee_inr': 30, 'gst_inr': 5.4, 'offer_code': null, 'offer_inr': 0, 'day': null, 'status': 'done', 'at': '2026-12-06T18:00:00'},
    {'id': 't1', 'kind': 'hire_fee', 'amount_inr': 0, 'fee_inr': 0, 'gst_inr': 0, 'offer_code': 'contractor_trial', 'offer_inr': 30, 'day': null, 'status': 'done', 'at': '2026-12-01T18:00:00'},
    {'id': 't0', 'kind': 'topup', 'amount_inr': 500, 'fee_inr': 0, 'gst_inr': 0, 'offer_code': null, 'offer_inr': 0, 'day': null, 'status': 'done', 'at': '2026-12-06T17:55:00'},
  ],
};
const Json _mProfile = {
  'gstin': null,
  'insurance': {'enabled': true, 'partner_live': false, 'cover_inr': 200000, 'support_phone': '+917973493558', 'pmsby_premium_inr': 20, 'insured_days': 12},
};

List<_Screen> _moneyScreens() => [
      _Screen('m_payment_offer_upi', _priya, () => PaymentScreen(state: state, jobId: 'j6', workerName: 'Venkat Rao', price: 1000, fee: 50, payment: _mPayOffer),
          scrollBottom: true),
      _Screen('m_payment_card', _priya, () => PaymentScreen(state: state, jobId: 'j6', workerName: 'Venkat Rao', price: 1000, fee: 50, payment: _mPayOffer),
          act: (t) async {
            // the card option sits below the fold in a lazy ListView: scroll it into view first
            await t.scrollUntilVisible(find.byIcon(Icons.credit_card_rounded), 200, scrollable: find.byType(Scrollable).first);
            await t.pump();
            await _tap(t, find.byIcon(Icons.credit_card_rounded));
          }),
      _Screen('m_receipt_labour_gst', _priya, () => ReceiptScreen(payment: _mReceiptLabourGst, workerName: 'Imran Shaikh', trades: const ['plumber']),
          scrollBottom: true),
      _Screen('m_fee_wallet', _anil, () => FeeWalletScreen(state: state, initial: _mWallet), scrollBottom: true),
      _Screen('m_fee_wallet_other', _anil, () => FeeWalletScreen(state: state, initial: _mWallet), act: (t) => _tap(t, find.byKey(const ValueKey('topup-other')))),
      _Screen('m_cash_choice', _anil, () => TeamJobScreen(state: state, jobId: 't2'), scrollBottom: true),
      _Screen('m_worker_paisa_mila', _ramesh, () => Scaffold(
            appBar: AppBar(title: const Text('BuildCrew')),
            body: ListView(padding: const EdgeInsets.all(16), children: [
              PaisaMilaPrompt(confirm: const {'day': '2026-12-07', 'amount_inr': 900, 'status': null}, onAnswer: (_) async {}),
              const SizedBox(height: 12),
              PaisaMilaPrompt(confirm: const {'day': '2026-12-06', 'amount_inr': 900, 'status': 'not_paid'}, onAnswer: (_) async {}),
              const SizedBox(height: 12),
              const MoneyTags(cash: true, paysDigitally: true, insured: true),
              const SizedBox(height: 12),
              const PriceLockedLine(),
              const SizedBox(height: 12),
              const YouGet100Banner(amount: 2700),
            ]),
          )),
      _Screen('m_worker_job_you_get', _ramesh, () => JobDetailScreen(state: state, jobId: 'j1'), scrollBottom: true),
      _Screen('m_insurance', _ramesh, () => WorkerInsuranceScreen(state: state, initial: _mProfile), scrollBottom: true),
      _Screen('m_offer_banner', _priya, () => const Scaffold(body: Padding(padding: EdgeInsets.all(16),
          child: OfferBanner(offers: {'first_booking': true, 'first_booking_cap_inr': 50})))),
    ];

// ------------------------------------------------------------------ payment v3 (25% advance, homeowner jobs) + visit bonus
// v1.1.1 owner example: P = Rs 100, Rs 30 fee -> 25 + 20 visiting + 30 + 9 GST = Rs 84 now, Rs 75 later
const Json _p3Pay = {
  'scheme': 'advance', 'advance_pct': 25, 'labour_inr': 100, 'advance_inr': 25, 'balance_inr': 75, 'visiting_fee_inr': 20, 'base_fee_inr': 30,
  'platform_fee_only_inr': 30, 'platform_fee_inr': 50, 'offer_code': null, 'offer_discount_inr': 0, 'fee_gst_inr': 9, 'labour_gst_inr': 0,
  'labour_gst_pct': 0, 'urgent_fee_inr': 0, 'referral_discount_inr': 0, 'card_charge_inr': 0, 'upi_total_inr': 84, 'card_charge_if_card_inr': 1.68,
  'amount_inr': 84, 'worker_payout_inr': 25, 'escrow_state': 'created',
};
// flagged trade (plumber), same P: + Govt GST on work 5% = Rs 5 -> Rs 89 now
final Json _p3PayPlumber = {
  ..._p3Pay, 'labour_gst_inr': 5, 'labour_gst_pct': 5, 'upi_total_inr': 89, 'card_charge_if_card_inr': 1.78, 'amount_inr': 89,
};
final Json _p3Receipt = {
  ..._p3Pay, 'id': 'pv3', 'escrow_state': 'released', 'refund_inr': 0, 'ref': 'BC-PV3', 'method': 'upi', 'paid_at': '2026-12-07T10:00:00',
  'released_at': '2026-12-07T18:00:00', 'advance_outcome': 'confirmed',
};
const Json _p3BalanceDue = {
  'state': 'due', 'amount_inr': 75, 'advance_inr': 25, 'price_inr': 100, 'advance_pct': 25, 'due': true, 'worker_name': 'Ramesh Pawar',
  'worker_upi': 'ramesh@okaxis', 'job_ref': 'BCJ1', 'auto_release_hours': 48, 'dispute_open': false,
};
const Json _p3BalanceWorker = {
  'state': 'due', 'amount_inr': 75, 'advance_inr': 25, 'price_inr': 100, 'advance_pct': 25, 'due': true, 'customer_name': 'Priya',
  'auto_release_hours': 48, 'dispute_open': false,
  'visit_bonus': {'amount_inr': 20, 'max_inr': 20, 'stars': null, 'basis': null, 'rated': false, 'status': 'pending', 'reason': null, 'pay_on': null},
};
// v1.1.1: rating-based bonus (max Rs 20 x stars / 5)
const Json _p3Bonus = {
  'month': '2026-12', 'pay_on': '2027-01-01', 'this_month_inr': 36, 'this_month_jobs': 2, 'earned_unpaid_inr': 56, 'pending_inr': 20, 'pending_jobs': 1,
  'awaiting_rating_jobs': 1, 'awaiting_rating_up_to_inr': 20, 'max_per_job_inr': 20, 'rating_based': true,
  'jobs': [
    {'id': 'vb1', 'job_id': 'j3', 'locality': 'Kothrud', 'customer_name': 'Priya', 'amount_inr': 16, 'max_inr': 20, 'stars': 4.0, 'basis': 'rating', 'rated': true,
      'status': 'earned', 'reason': null, 'month': '2026-12', 'date': '2026-12-20', 'pay_on': '2027-01-01'},
    {'id': 'vb4', 'job_id': 'j9', 'locality': 'Wakad', 'customer_name': 'Sunita', 'amount_inr': 20, 'max_inr': 20, 'stars': 5.0, 'basis': 'auto', 'rated': true,
      'status': 'earned', 'reason': null, 'month': '2026-12', 'date': '2026-12-18', 'pay_on': '2027-01-01'},
    {'id': 'vb5', 'job_id': 'j10', 'locality': 'Hinjewadi', 'customer_name': 'Rahul', 'amount_inr': 20, 'max_inr': 20, 'stars': null, 'basis': null, 'rated': false,
      'status': 'earned', 'reason': null, 'month': '2026-12', 'date': '2026-12-24', 'pay_on': '2027-01-01'},
    {'id': 'vb2', 'job_id': 'j7', 'locality': 'Baner', 'customer_name': 'Neha', 'amount_inr': 20, 'max_inr': 20, 'stars': null, 'basis': null, 'rated': false,
      'status': 'pending', 'reason': null, 'month': null, 'date': '2026-12-22', 'pay_on': null},
    {'id': 'vb6', 'job_id': 'j11', 'locality': 'Pimpri', 'customer_name': 'Kiran', 'amount_inr': 20, 'max_inr': 20, 'stars': null, 'basis': 'cancel', 'rated': true,
      'status': 'earned', 'reason': null, 'month': '2026-12', 'date': '2026-12-15', 'pay_on': '2027-01-01'},
    {'id': 'vb3', 'job_id': 'j8', 'locality': 'Aundh', 'customer_name': 'Anil', 'amount_inr': 20, 'max_inr': 20, 'stars': 5.0, 'basis': 'rating', 'rated': true,
      'status': 'forfeited', 'reason': 'refix', 'month': '2026-12', 'date': '2026-12-10', 'pay_on': null},
  ],
  'payouts': [{'month': '2026-11', 'amount_inr': 90, 'jobs': 3, 'paid_on': '2026-12-01'}],
};

List<_Screen> _pay3Screens() => [
      _Screen('p3_payment_homeowner', _priya, () => PaymentScreen(state: state, jobId: 'j6', workerName: 'Ramesh Pawar', price: 100, fee: 30, payment: _p3Pay),
          scrollBottom: true),
      _Screen('p3_payment_plumber_gst5', _priya, () => PaymentScreen(state: state, jobId: 'j6', workerName: 'Imran Shaikh', price: 100, fee: 30, payment: _p3PayPlumber),
          scrollBottom: true),
      _Screen('p3_pay_later_upi', _priya, () => Scaffold(
            appBar: AppBar(title: const Text('BuildCrew')),
            body: ListView(padding: const EdgeInsets.all(16), children: [
              DirectPayCard(balance: _p3BalanceDue, onPaid: (_, __) async {}),
              const SizedBox(height: 12),
              const PayLaterBox(workerName: 'Ramesh Pawar', amount: 75),
              const SizedBox(height: 12),
              const QuoteSplitLine(split: {'now_inr': 84, 'later_inr': 75}),
            ]),
          )),
      _Screen('p3_ive_paid_sheet', _priya, () => Scaffold(
            appBar: AppBar(title: const Text('BuildCrew')),
            body: ListView(padding: const EdgeInsets.all(16), children: [DirectPayCard(balance: _p3BalanceDue, onPaid: (_, __) async {})]),
          ), act: (t) => _tap(t, find.byKey(const ValueKey('ivePaidBtn')))),
      _Screen('p3_worker_balance', _ramesh, () => Scaffold(
            appBar: AppBar(title: const Text('BuildCrew')),
            body: ListView(padding: const EdgeInsets.all(16), children: [
              WorkerBalancePrompt(balance: _p3BalanceWorker, onAnswer: (_) async {}),
              const SizedBox(height: 12),
              WorkerBalancePrompt(balance: {..._p3BalanceWorker, 'state': 'marked', 'method': 'upi'}, onAnswer: (_) async {}),
              const SizedBox(height: 12),
              WorkerBalancePrompt(balance: {..._p3BalanceWorker, 'state': 'not_paid'}, onAnswer: (_) async {}),
              const SizedBox(height: 12),
              const WorkerSplitBanner(price: 100, visitBonus: 20),
              const SizedBox(height: 12),
              const WorkerSplitBanner(price: 100, visitBonus: 16, bonusStars: 4, bonusMax: 20),
            ]),
          )),
      _Screen('p3_receipt_direct', _priya, () => ReceiptScreen(payment: _p3Receipt, workerName: 'Ramesh Pawar', trades: const ['mason'],
          balance: {..._p3BalanceDue, 'state': 'confirmed', 'method': 'upi'}), scrollBottom: true),
      _Screen('p3_worker_upi', _ramesh, () => WorkerPaymentsScreen(state: state, initial: const {'upi_id': null, 'visit_bonus': _p3Bonus})),
      _Screen('p3_worker_visit_bonus', _ramesh, () => Scaffold(
            appBar: AppBar(title: const Text('BuildCrew')),
            body: ListView(padding: const EdgeInsets.all(16), children: const [VisitBonusCard(bonus: _p3Bonus)]),
          ), scrollBottom: true),
    ];

// ------------------------------------------------------------------ wk5: "Paisa mila?" first, big green visit bonus
// Seed: Ramesh's job jp (assignment ap) is done; Priya marked the Rs 900 balance paid by UPI; Ramesh has not answered.
Json _wk5FeedJob() => {
      'id': 'jx', 'kind': 'single', 'thumbnails': <String>[], 'trades': [{'code': 'mason'}, {'code': 'plumber'}], 'locality': 'Kothrud', 'distance_km': 1.2,
      'posted_at': DateTime.now().subtract(const Duration(hours: 1)).toIso8601String(), 'work_count': 2, 'visit_bonus_inr': 20,
    };

List<_Screen> _wk5Screens() => [
      _Screen('wk5_worker_home', _ramesh, () => WorkerShell(state: state), scrollBottom: true),
      _Screen('wk5_worker_earnings_bonus', _ramesh, () => WorkerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.currency_rupee_rounded))),
      _Screen('wk5_my_work_paisa_mila', _ramesh, () => AssignmentScreen(state: state, assignmentId: 'ap'), scrollBottom: true),
      _Screen('wk5_job_detail_bonus', _ramesh, () => JobDetailScreen(state: state, jobId: 'j1')),
      _Screen('wk5_feed_bonus_chip', _ramesh, () => Scaffold(
            appBar: AppBar(title: const Text('BuildCrew')),
            body: ListView(padding: const EdgeInsets.all(16), children: [
              JobCard(job: _wk5FeedJob(), onTap: () {}, lang: state.language ?? 'en'),
              const SizedBox(height: 12),
              const BonusHero(bonus: {'this_month_inr': 0, 'this_month_jobs': 0, 'max_per_job_inr': 20}),
              const SizedBox(height: 12),
              const BonusStrip(max: 20),
            ]),
          )),
      _Screen('wk5_bonus_success', _ramesh, () => Scaffold(
            appBar: AppBar(title: const Text('BuildCrew')),
            body: ListView(padding: const EdgeInsets.all(16), children: [
              BonusSuccessView(
                  balance: const {'advance_inr': 300, 'visit_bonus': {'amount_inr': 16, 'max_inr': 20, 'basis': 'rating', 'status': 'earned', 'pay_on': '2027-01-01'}},
                  onDone: () {}),
              const Divider(height: 32),
              BonusSuccessView(
                  balance: const {'advance_inr': 300, 'visit_bonus': {'amount_inr': 20, 'max_inr': 20, 'basis': null, 'status': 'earned', 'pay_on': '2027-01-01'}},
                  onDone: () {}),
            ]),
          )),
    ];

List<_Screen> _feat2Screens() => [
      _Screen('f2_availability', _ramesh, () => AvailabilityScreen(state: state), scrollBottom: true),
      _Screen('f2_invite_worker', _ramesh, () => InviteScreen(state: state), scrollBottom: true),
      _Screen('f2_invite_customer', _priya, () => InviteScreen(state: state), scrollBottom: true),
      _Screen('f2_business_details', _anil, () => BusinessDetailsScreen(state: state), scrollBottom: true),
      _Screen('f2_receipt_download_bill', _priya, () => ReceiptScreen(payment: _f2Payment!, workerName: 'Harpreet Singh', trades: const ['carpenter'], state: state, jobId: _f2Payment!['job_id'] as String),
          scrollBottom: true, prepare: () async {
        final all = await state.api.payments();
        _f2Payment = all.firstWhere((p) => const ['held', 'released', 'split'].contains(p['escrow_state']));
      }),
      _Screen('f2_contractor_site_bill', _anil, () => TeamJobScreen(state: state, jobId: 't1'), scrollBottom: true),
      _Screen('f2_browse_free_chips', _priya, () => BrowseWorkersScreen(state: state)),
    ];

// ------------------------------------------------------------------ feed: compact bonus line + compact job cards (NEW, newest first) + quick Send price
Future<void> _feedPrepare() async {
  await const FeedFilters().save(); // default order (newest first), no chips
  await SeenJobs.clear(); // every recent job shows its NEW badge
}

/// The first job card's ⋮ menu (Save for later / Not interested).
Finder _jobMenu() => find.byWidgetPredicate((w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('jobMore-')).first;

/// The orange "Send price" on jn1 (seed: the newest demo job, one work card -> the quick sheet).
Finder _quickQuoteJn1() => find.byKey(const ValueKey('quickQuote-jn1'));

List<_Screen> _feedScreens() => [
      _Screen('feed_worker_home', _ramesh, () => WorkerShell(state: state), prepare: _feedPrepare, scrollBottom: true),
      _Screen('feed_quick_quote_sheet', _ramesh, () => WorkerShell(state: state), prepare: _feedPrepare,
          act: (t) => _tapScrolled(t, _quickQuoteJn1()), scrollBottom: true),
    ];

// ------------------------------------------------------------------ fx7: no fair price, posted-time chips, ride estimate + route, quotes list
/// A fake road route for screenshots (no network in tests): from the asked start to the asked end with one bend.
Future<Map<String, dynamic>?> _fx7FakeRoute(String url) async {
  final m = RegExp(r'driving/([\d.\-]+),([\d.\-]+);([\d.\-]+),([\d.\-]+)').firstMatch(url);
  if (m == null) return null;
  final fLng = double.parse(m[1]!), fLat = double.parse(m[2]!), tLng = double.parse(m[3]!), tLat = double.parse(m[4]!);
  return {
    'routes': [
      {
        'distance': 6200.0,
        'duration': 1080.0,
        'geometry': {
          'coordinates': [
            [fLng, fLat],
            [fLng + (tLng - fLng) * 0.6, fLat + (tLat - fLat) * 0.2],
            [tLng, tLat],
          ]
        }
      }
    ]
  };
}

List<_Screen> _fx7Screens() => [
      _Screen('fx7_worker_job_detail', _ramesh, () => JobDetailScreen(state: state, jobId: 'jn1'), prepare: () async {
        await _feedPrepare();
        RouteService.instance.clear();
        RouteService.httpGet = _fx7FakeRoute;
      }, cleanup: () => RouteService.httpGet = null, scrollBottom: true),
      _Screen('fx7_worker_job_detail_offline', _ramesh, () => JobDetailScreen(state: state, jobId: 'jn1'), prepare: () async {
        await _feedPrepare();
        RouteService.instance.clear();
      }),
      _Screen('fx7_worker_feed', _ramesh, () => WorkerShell(state: state), prepare: _feedPrepare, scrollBottom: true),
      _Screen('fx7_quick_quote_sheet', _ramesh, () => WorkerShell(state: state), prepare: _feedPrepare,
          act: (t) => _tapScrolled(t, _quickQuoteJn1()), scrollBottom: true),
      _Screen('fx7_customer_quotes', _neha, () => CustomerJobScreen(state: state, jobId: 'j2'), scrollBottom: true),
      _Screen('fx7_post_job_where', _priya, () => PostJobScreen(state: state, initialStep: 2)),
    ];

// ------------------------------------------------------------------ scheduled re-fix (request -> worker proposes -> customer confirms)
String? _rfJobId, _rfAid;

String _rfDay(int n) {
  final d = DateTime.now().add(Duration(days: n));
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

/// A FRESH re-fix request on Priya's finished plumber job "jw" (Imran): any open one from an earlier run is cancelled
/// first (a cancelled visit does not count against the limit). Ends signed in as [back].
Future<void> _rfFresh({String back = _priya}) async {
  await state.switchAccount(_priya);
  final open = (((await state.api.customerJob('jw'))['assignment'] as Map?)?['warranty'] as Map?)?['open_job_id'] as String?;
  if (open != null) {
    try {
      await state.api.cancelJob(open);
    } catch (_) {}
  }
  final r = await state.api.requestRefix('jw', reason: 'Tap joint is dripping again under the sink', photos: const ['photos/leak_1.jpg']);
  _rfJobId = r['job_id'] as String;
  _rfAid = r['assignment_id'] as String;
  if (back != _priya) await state.switchAccount(back);
}

/// Imran proposes tomorrow morning (as himself). Ends signed in as Priya.
Future<void> _rfPropose() async {
  if (_rfJobId == null) await _rfFresh();
  await state.switchAccount(_imran);
  try {
    await state.api.proposeRefixTime(_rfAid!, day: _rfDay(1), slot: 'morning');
  } catch (_) {} // already proposed (the demo's sample worker may have done it)
  await state.switchAccount(_priya);
}

/// ... and Priya confirms it. Ends signed in as [back]. Idempotent (an already scheduled re-fix stays as it is).
Future<void> _rfConfirm({String back = _priya}) async {
  await _rfPropose();
  try {
    await state.api.confirmRefixTime(_rfJobId!);
  } catch (_) {}
  if (back != _priya) await state.switchAccount(back);
}

Json _rfA(String phase, {String state = 'requested', Map<String, dynamic>? extra}) {
  final t = DateTime.now().add(const Duration(days: 1));
  return {
    'id': 'rf-$phase', 'customer_name': 'Priya Sharma', 'job': {'locality': 'Kothrud', 'status': 'assigned'},
    'refix': {
      'phase': phase, 'state': state, 'reason': 'Kitchen tap joint is dripping again under the sink',
      'respond_by': DateTime.now().add(const Duration(hours: 20)).toIso8601String(), 'window_until': _rfDay(3),
      'slot': phase == 'waiting_worker' ? null : 'morning',
      'slot_start': phase == 'waiting_worker' ? null : DateTime(t.year, t.month, t.day, 8).toIso8601String(),
      'response_hours': 24, 'can_cancel': true, 'pref': phase == 'waiting_worker' ? {'date': _rfDay(2), 'slot': 'evening'} : null,
      'start_from': DateTime(t.year, t.month, t.day, 6).toIso8601String(),
      ...?extra,
    },
  };
}

List<_Screen> _refixScreens() => [
      // customer: "Request sent to Imran. He will suggest a time" - nobody is shown moving
      _Screen('rf_customer_request_sent', _priya, () => CustomerJobScreen(state: state, jobId: _rfJobId ?? 'jw'), prepare: _rfFresh, scrollBottom: true),
      // worker: the re-fix request card at the top of his home ("Choose a time" / "Can't do it")
      _Screen('rf_worker_home_request', _imran, () => WorkerShell(state: state), prepare: () => _rfFresh(back: _imran)),
      // worker: "When can you come?" (days inside the window, past slots of today hidden)
      _Screen('rf_worker_choose_time', _imran, () => AssignmentScreen(state: state, assignmentId: _rfAid ?? 'a4'),
          act: (t) => _tap(t, find.byKey(const ValueKey('rfChooseBtn')))),
      _Screen('rf_worker_cant_do', _imran, () => AssignmentScreen(state: state, assignmentId: _rfAid ?? 'a4'),
          act: (t) => _tap(t, find.byKey(const ValueKey('rfCantBtn')))),
      // customer: "Imran suggested a time" -> Confirm / Ask for another time
      _Screen('rf_customer_confirm_time', _priya, () => CustomerJobScreen(state: state, jobId: _rfJobId ?? 'jw'), prepare: _rfPropose),
      // both sides once confirmed: "Re-fix scheduled: Tomorrow, Morning 8-11 with Imran"
      _Screen('rf_customer_scheduled', _priya, () => CustomerJobScreen(state: state, jobId: _rfJobId ?? 'jw'), prepare: _rfConfirm, scrollBottom: true),
      _Screen('rf_worker_scheduled', _imran, () => AssignmentScreen(state: state, assignmentId: _rfAid ?? 'a4'), scrollBottom: true,
          prepare: () => _rfConfirm(back: _imran)),
      _Screen('rf_worker_home_scheduled', _imran, () => WorkerShell(state: state)),
      // every card state side by side (support / waiting) for both apps
      _Screen('rf_cards', _priya, () => Scaffold(
            appBar: AppBar(title: const Text('BuildCrew')),
            body: ListView(padding: const EdgeInsets.all(16), children: [
              RefixCustomerCard(refix: _rfA('waiting_worker')['refix'] as Map, workerName: 'Imran Shaikh', onCancel: () {}),
              const SizedBox(height: 12),
              RefixCustomerCard(refix: _rfA('waiting_customer', state: 'proposed')['refix'] as Map, workerName: 'Imran Shaikh', onConfirm: () {}, onAnother: () {}, onCancel: () {}),
              const SizedBox(height: 12),
              RefixCustomerCard(refix: _rfA('scheduled', state: 'scheduled')['refix'] as Map, workerName: 'Imran Shaikh', onCancel: () {}),
              const SizedBox(height: 12),
              RefixCustomerCard(refix: _rfA('support', state: 'worker_declined', extra: {'escalation': 'declined', 'decline_reason': 'unwell'})['refix'] as Map,
                  workerName: 'Imran Shaikh', onCancel: () {}),
              const SizedBox(height: 12),
              RefixWorkerCard(a: _rfA('waiting_worker'), lang: state.language ?? 'en', onChoose: () {}, onDecline: () {}),
              const SizedBox(height: 12),
              RefixWorkerCard(a: _rfA('waiting_customer', state: 'proposed'), lang: state.language ?? 'en', onOpen: () {}),
              const SizedBox(height: 12),
              RefixWorkerCard(a: _rfA('scheduled', state: 'scheduled', extra: {'can_start': true}), lang: state.language ?? 'en', onOpen: () {}),
            ]),
          ), scrollBottom: true),
    ];

// ------------------------------------------------------------------ design pass: worker home v3, job card states, empty feed, restyled screens
Json _dsJob(String id, {String? ai, Duration age = const Duration(minutes: 12), bool quoted = false, bool urgent = false, int works = 1,
        List<String> trades = const ['plumber'], bool fair = true, Map? audio, bool saved = false, Map? direct}) =>
    {
      'id': id, 'kind': 'single', 'thumbnails': <String>[], 'trades': [for (final t in trades) {'code': t}], 'locality': 'Jalandhar-II',
      'distance_km': 4.9, 'posted_at': DateTime.now().subtract(age).toIso8601String(), 'work_count': works, 'visit_bonus_inr': 20,
      'already_bid': quoted, 'my_price_inr': quoted ? 1450 : null, 'urgent': urgent, 'saved': saved, 'direct': direct, 'audio': audio,
      'scheduled_for': DateTime.now().add(const Duration(hours: 3)).toIso8601String(), 'time_slot': null,
      if (ai != null) 'ai': {'text': ai, 'lang': 'en'},
      if (fair) 'fair_low_inr': 1100,
      if (fair) 'fair_high_inr': 1750,
    };

List<_Screen> _designScreens() => [
      _Screen('ds_worker_home', _ramesh, () => WorkerShell(state: state), prepare: _feedPrepare, scrollBottom: true),
      _Screen('ds_job_card_states', _ramesh, () {
        final lang = state.language ?? 'en';
        return Scaffold(
          appBar: AppBar(title: const Text('BuildCrew')),
          body: ListView(padding: const EdgeInsets.all(16), children: [
            JobCard(job: _dsJob('dsNew', ai: 'Kitchen sink pipe is leaking under the counter; replace the joint and check the tap', works: 2,
                trades: const ['plumber', 'mason']), isNew: true, onTap: () {}, onQuote: () {}, onSave: () {}, onHide: () {}, lang: lang),
            const SizedBox(height: 12),
            JobCard(job: _dsJob('dsUrgent', ai: 'Water tank overflow pipe broke, water on the roof', urgent: true, age: const Duration(minutes: 3),
                audio: const {'url': 'asset:x.ogg', 'duration_sec': 24}), isNew: true, onTap: () {}, onQuote: () {}, onSave: () {}, onHide: () {}, lang: lang),
            const SizedBox(height: 12),
            JobCard(job: _dsJob('dsQuoted', ai: 'Fix two loose bathroom tiles and re-grout the corner', quoted: true, trades: const ['mason'], age: const Duration(hours: 5)),
                onTap: () {}, onSave: () {}, onHide: () {}, lang: lang),
            const SizedBox(height: 12),
            JobCard(job: _dsJob('dsSaved', trades: const ['electrician'], fair: false, saved: true, age: const Duration(hours: 30)),
                saved: true, onTap: () {}, onQuote: () {}, onSave: () {}, onHide: () {}, lang: lang),
            const SizedBox(height: 12),
            JobCard(job: _dsJob('dsDirect', ai: 'Paint the front gate and grill', trades: const ['painter'], direct: const {'customer_name': 'Priya Sharma'}),
                workerName: 'Ramesh', onTap: () {}, onDecline: () {}, lang: lang),
          ]),
        );
      }, scrollBottom: true),
      _Screen('ds_feed_empty', _ramesh, () => Scaffold(
            appBar: AppBar(title: const Text('BuildCrew')),
            body: ListView(padding: const EdgeInsets.all(16), children: [
              HomeSummaryStrip(bonus: const {'this_month_inr': 0, 'this_month_jobs': 0, 'max_per_job_inr': 20}, onBonus: () {}, todoCount: 0, onTodo: () {}),
              FeedEmptyState(onCheckAgain: () {}, onClearFilters: () {}),
            ]),
          )),
      _Screen('ds_worker_job_detail', _ramesh, () => JobDetailScreen(state: state, jobId: 'jn1'), prepare: _feedPrepare, scrollBottom: true),
      _Screen('ds_worker_bids', _ramesh, () => WorkerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.receipt_long_outlined)), scrollBottom: true),
      _Screen('ds_worker_profile', _ramesh, () => WorkerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.person_outline_rounded)), scrollBottom: true),
      _Screen('ds_customer_home', _priya, () => CustomerShell(state: state), scrollBottom: true),
      _Screen('ds_customer_bookings', _priya, () => CustomerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.assignment_outlined)), scrollBottom: true),
    ];

// ------------------------------------------------------------------ imp2: feed filters, hide / undo, saved jobs, earnings insights, walkthrough
Future<void> _nextSlides(WidgetTester t, int n) async {
  for (var i = 0; i < n; i++) {
    await _tap(t, find.byKey(const ValueKey('walkNext')));
  }
}

String? _i2Target; // the job the first card of Ramesh's default feed shows: hidden / saved by a screen below, restored by its cleanup

Future<void> _i2PickTarget() async {
  await const FeedFilters().save(); // an earlier "no match" screen may have left tight filters behind
  final feed = await state.api.workerFeed();
  _i2Target = const FeedFilters().apply(feed.where((j) => j['direct'] == null).toList()).first['id'] as String;
}

List<_Screen> _imp2Screens() => [
      // ---- worker feed with the chip row (default: Best for you, nothing hidden)
      _Screen('i2_feed_filters', _ramesh, () => WorkerShell(state: state), scrollBottom: true),
      // ---- the "How far?" sheet
      _Screen('i2_feed_distance_sheet', _ramesh, () => WorkerShell(state: state), act: (t) => _tapScrolled(t, find.byKey(const ValueKey('chipNear')))),
      // ---- the sort sheet
      _Screen('i2_feed_sort_sheet', _ramesh, () => WorkerShell(state: state), act: (t) => _tapScrolled(t, find.byKey(const ValueKey('chipSort')))),
      // ---- chips that hide everything -> "No jobs match" + Clear filters
      _Screen('i2_feed_no_match', _ramesh, () => WorkerShell(state: state), prepare: () async {
        await const FeedFilters(maxKm: 3, urgentOnly: true, trade: 'painter', when: FeedWhen.tomorrow).save();
      }, cleanup: () => const FeedFilters().save()),
      // ---- "Not interested": the why-sheet, then the Undo snackbar
      _Screen('i2_hide_reason_sheet', _ramesh, () => WorkerShell(state: state), prepare: _i2PickTarget, act: (t) async {
        // cards build lazily: scroll down until a card's ⋮ menu exists, then open it and pick "Not interested"
        final more = _jobMenu();
        try {
          await t.scrollUntilVisible(more, 300, maxScrolls: 30,
              scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first);
        } catch (_) {
          return; // nothing to hide on this phone size
        }
        await t.pump(const Duration(milliseconds: 100));
        await _tap(t, more);
        await _tap(t, find.byKey(const ValueKey('markHide')));
      }),
      _Screen('i2_hidden_undo', _ramesh, () => WorkerShell(state: state), prepare: _i2PickTarget, act: (t) async {
        // cards build lazily: scroll down until a card's ⋮ menu exists, then open it and pick "Not interested"
        final more = _jobMenu();
        try {
          await t.scrollUntilVisible(more, 300, maxScrolls: 30,
              scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first);
        } catch (_) {
          return; // nothing to hide on this phone size
        }
        await t.pump(const Duration(milliseconds: 100));
        await _tap(t, more);
        await _tap(t, find.byKey(const ValueKey('markHide')));
        await _tap(t, find.byIcon(Icons.money_off_rounded)); // "Low pay"
      }, cleanup: () {
        state.api.unhideJob(_i2Target!); // put the job back for the screens after this one
      }),
      // ---- To-do with a Saved section
      _Screen('i2_saved_jobs', _ramesh, () => WorkerTodoScreen(state: state), prepare: () async {
        await _i2PickTarget();
        await state.api.saveJob(_i2Target!);
      }, scrollBottom: true, cleanup: () {
        state.api.unsaveJob(_i2Target!);
      }),
      // ---- earnings: weekly bars, this vs last week, average per day, best trade / area, work history by month
      _Screen('i2_earnings_insights', _ramesh, () => WorkerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.currency_rupee_rounded)), scrollBottom: true),
      _Screen('i2_earnings_insights_new_worker', _selvam, () => WorkerShell(state: state), act: (t) => _tap(t, _navIcon(Icons.currency_rupee_rounded)), scrollBottom: true),
      // ---- first-run walkthrough, 3 slides per role
      for (final kind in const ['customer', 'worker', 'contractor'])
        for (var n = 0; n < 3; n++)
          _Screen('i2_walkthrough_${kind}_${n + 1}', null, () => WalkthroughScreen(state: state, kind: kind), act: (t) => _nextSlides(t, n)),
    ];

void main() {
  DemoApi.requireVoice = false; // these suites post many jobs without recording; the rule has its own test
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    AppImage.allowNetwork = false;
    SharedPreferences.setMockInitialValues({});
    _installMocks();
    await _loadFonts();
    state = await AppState.load(); // DemoApi-backed (no API_BASE_URL defined in tests)
    // no background sync in widget tests: its timers would outlive each screen (Pollers fall back to their own ticks)
    SyncService.current?.stop();
    // Outbox owns a never-cancelled periodic timer: start it here, outside any fake-async test zone.
    await Outbox.instance.init(state.api);
    // A short conversation on job j3 (Priya <-> Harpreet): customer 2 msgs, worker 1 reply.
    await _asSend(_priya, 'j3', 'w7', 'Namaste, kal subah aa sakte ho?');
    await state.api.sendChat('j3', 'w7', 'Address Aundh, Pune. Pehle photo dekh lena.');
    await _asSend(_harpreet, 'j3', 'c1', 'Ji, main subah 9 baje aa jaunga. Naya hinge aur handle saath laaunga.');
  });

  setUp(_installMocks);

  const sizes = [(360.0, 800.0, 2.0), (320.0, 640.0, 3.0)];
  for (final lang in const ['en', 'hi']) {
    for (final (w, h, dpr) in sizes) {
      testWidgets('key screens: $lang ${w.toInt()}x${h.toInt()}', (t) async {
        await _runScreens(t, _coreScreens(), lang, w, h, dpr);
      }, timeout: const Timeout(Duration(minutes: 8)));
    }
    testWidgets('extra screens: $lang 360x800', (t) async {
      await _runScreens(t, _extraScreens(lang), lang, 360, 800, 2);
    }, timeout: const Timeout(Duration(minutes: 5)));
    for (final (w, h, dpr) in sizes) {
      testWidgets('trust & worker screens: $lang ${w.toInt()}x${h.toInt()}', (t) async {
        await _runScreens(t, _trustScreens(), lang, w, h, dpr);
      }, timeout: const Timeout(Duration(minutes: 5)));
    }
  }

  // ---- money v2: payment with offer + UPI/card, receipt with Govt GST on work, fee wallet, cash choice, Paisa mila, insurance
  for (final lang in const ['en', 'hi']) {
    for (final (w, h, dpr) in sizes) {
      testWidgets('money screens: $lang ${w.toInt()}x${h.toInt()}', (t) async {
        await _runScreens(t, _moneyScreens(), lang, w, h, dpr);
      }, timeout: const Timeout(Duration(minutes: 6)));
    }
    testWidgets('money screens at 1.3x: $lang 360x800', (t) async {
      await _runScreens(t, _moneyScreens(), lang, 360, 800, 2, textScale: 1.3);
    }, timeout: const Timeout(Duration(minutes: 6)));
  }
  testWidgets('money screens at 1.5x: en 360x800', (t) async {
    await _runScreens(t, _moneyScreens(), 'en', 360, 800, 2, textScale: 1.5);
  }, timeout: const Timeout(Duration(minutes: 6)));

  // ---- payment v3: homeowner payment screen, pay later directly (UPI), "I've paid" sheet, worker Paisa mila, receipt note, UPI ID, visit bonus
  for (final lang in const ['en', 'hi']) {
    for (final (w, h, dpr) in sizes) {
      testWidgets('payment v3 screens: $lang ${w.toInt()}x${h.toInt()}', (t) async {
        await _runScreens(t, _pay3Screens(), lang, w, h, dpr);
      }, timeout: const Timeout(Duration(minutes: 5)));
    }
    testWidgets('payment v3 screens at 1.3x: $lang 360x800', (t) async {
      await _runScreens(t, _pay3Screens(), lang, 360, 800, 2, textScale: 1.3);
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
  testWidgets('payment v3 screens at 1.5x: en 360x800', (t) async {
    await _runScreens(t, _pay3Screens(), 'en', 360, 800, 2, textScale: 1.5);
  }, timeout: const Timeout(Duration(minutes: 5)));

  // ---- wk5: worker home with the "Paisa mila?" card + big green bonus banner, earnings bonus header, feed bonus pill, celebration
  for (final lang in const ['en', 'hi']) {
    for (final (w, h, dpr) in sizes) {
      testWidgets('wk5 screens: $lang ${w.toInt()}x${h.toInt()}', (t) async {
        await _runScreens(t, _wk5Screens(), lang, w, h, dpr);
      }, timeout: const Timeout(Duration(minutes: 6)));
    }
    testWidgets('wk5 screens at 1.3x: $lang 360x800', (t) async {
      await _runScreens(t, _wk5Screens(), lang, 360, 800, 2, textScale: 1.3);
    }, timeout: const Timeout(Duration(minutes: 6)));
  }
  testWidgets('wk5 screens at 1.5x: en 360x800', (t) async {
    await _runScreens(t, _wk5Screens(), 'en', 360, 800, 2, textScale: 1.5);
  }, timeout: const Timeout(Duration(minutes: 6)));
  testWidgets('wk5 screens at 1.5x: en 320x640', (t) async {
    await _runScreens(t, _wk5Screens(), 'en', 320, 640, 3, textScale: 1.5);
  }, timeout: const Timeout(Duration(minutes: 6)));

  // ---- feed: worker home with the compact bonus line + compact feed (NEW badges, newest first), quick Send price sheet
  for (final lang in const ['en', 'hi']) {
    for (final (w, h, dpr) in sizes) {
      testWidgets('feed screens: $lang ${w.toInt()}x${h.toInt()}', (t) async {
        await _runScreens(t, _feedScreens(), lang, w, h, dpr);
      }, timeout: const Timeout(Duration(minutes: 5)));
    }
    testWidgets('feed screens at 1.3x: $lang 360x800', (t) async {
      await _runScreens(t, _feedScreens(), lang, 360, 800, 2, textScale: 1.3);
    }, timeout: const Timeout(Duration(minutes: 5)));
  }
  testWidgets('feed screens at 1.5x: en 360x800', (t) async {
    await _runScreens(t, _feedScreens(), 'en', 360, 800, 2, textScale: 1.5);
  }, timeout: const Timeout(Duration(minutes: 5)));
  testWidgets('feed screens at 1.5x: en 320x640', (t) async {
    await _runScreens(t, _feedScreens(), 'en', 320, 640, 3, textScale: 1.5);
  }, timeout: const Timeout(Duration(minutes: 5)));

  // ---- fx7: job detail (ride estimate + route + Directions, empty price field), feed time chips, quick sheet, customer quotes
  for (final lang in const ['en', 'hi']) {
    for (final (w, h, dpr) in sizes) {
      testWidgets('fx7 screens: $lang ${w.toInt()}x${h.toInt()}', (t) async {
        await _runScreens(t, _fx7Screens(), lang, w, h, dpr);
      }, timeout: const Timeout(Duration(minutes: 8)));
    }
    testWidgets('fx7 screens at 1.3x: $lang 360x800', (t) async {
      await _runScreens(t, _fx7Screens(), lang, 360, 800, 2, textScale: 1.3);
    }, timeout: const Timeout(Duration(minutes: 8)));
  }
  testWidgets('fx7 worker screens at 1.5x: en 320x640', (t) async {
    await _runScreens(t, _fx7Screens().where((s) => !s.name.contains('customer') && !s.name.contains('post_job')).toList(), 'en', 320, 640, 3, textScale: 1.5);
  }, timeout: const Timeout(Duration(minutes: 8)));

  // ---- scheduled re-fix: request sent, worker request card + choose-time / can't-do sheets, confirm card, scheduled (both sides)
  for (final lang in const ['en', 'hi']) {
    for (final (w, h, dpr) in sizes) {
      testWidgets('re-fix screens: $lang ${w.toInt()}x${h.toInt()}', (t) async {
        await _runScreens(t, _refixScreens(), lang, w, h, dpr);
      }, timeout: const Timeout(Duration(minutes: 6)));
    }
    testWidgets('re-fix screens at 1.3x: $lang 360x800', (t) async {
      await _runScreens(t, _refixScreens(), lang, 360, 800, 2, textScale: 1.3);
    }, timeout: const Timeout(Duration(minutes: 6)));
  }
  testWidgets('re-fix worker screens at 1.5x: en 320x640', (t) async {
    await _runScreens(t, _refixScreens().where((s) => s.name.startsWith('rf_worker') || s.name == 'rf_cards').toList(), 'en', 320, 640, 3, textScale: 1.5);
  }, timeout: const Timeout(Duration(minutes: 6)));

  // ---- design pass: worker home v3 (greeting bar, bonus + To do strip, compact chips, cards v3), card states, empty feed,
  //      job detail / My quotes / profile, customer home / bookings
  for (final lang in const ['en', 'hi']) {
    for (final (w, h, dpr) in sizes) {
      testWidgets('design screens: $lang ${w.toInt()}x${h.toInt()}', (t) async {
        await _runScreens(t, _designScreens(), lang, w, h, dpr);
      }, timeout: const Timeout(Duration(minutes: 8)));
    }
    testWidgets('design screens at 1.3x: $lang 360x800', (t) async {
      await _runScreens(t, _designScreens(), lang, 360, 800, 2, textScale: 1.3);
    }, timeout: const Timeout(Duration(minutes: 8)));
  }
  // 1.5x: the worker screens (the customer side is checked up to 1.3x, like the rest of the customer suite); on the 320 dp
  // phone the redesigned home, the card states and the empty feed
  List<_Screen> worker15() => _designScreens().where((s) => !s.name.startsWith('ds_customer')).toList();
  List<_Screen> home15() => _designScreens().where((s) => const ['ds_worker_home', 'ds_job_card_states', 'ds_feed_empty'].contains(s.name)).toList();
  testWidgets('design screens at 1.5x: en 360x800', (t) async {
    await _runScreens(t, worker15(), 'en', 360, 800, 2, textScale: 1.5);
  }, timeout: const Timeout(Duration(minutes: 8)));
  for (final lang in const ['en', 'hi']) {
    testWidgets('design home at 1.5x: $lang 320x640', (t) async {
      await _runScreens(t, home15(), lang, 320, 640, 3, textScale: 1.5);
    }, timeout: const Timeout(Duration(minutes: 8)));
  }

  // ---- availability calendar, invite & earn, GST bills
  for (final lang in const ['en', 'hi']) {
    for (final (w, h, dpr) in sizes) {
      testWidgets('availability, invites, bills: $lang ${w.toInt()}x${h.toInt()}', (t) async {
        await _runScreens(t, _feat2Screens(), lang, w, h, dpr);
      }, timeout: const Timeout(Duration(minutes: 5)));
    }
    testWidgets('availability, invites, bills at 1.3x: $lang 360x800', (t) async {
      await _runScreens(t, _feat2Screens(), lang, 360, 800, 2, textScale: 1.3);
    }, timeout: const Timeout(Duration(minutes: 5)));
  }

  // ---- large system font (accessibility): 1.3x in en + hi, 1.5x in en, phone-sized 360x800
  for (final lang in const ['en', 'hi']) {
    testWidgets('large font 1.3x worker/onboarding/auth/help: $lang 360x800', (t) async {
      await _runScreens(t, _largeFontWorkerScreens(), lang, 360, 800, 2, textScale: 1.3);
    }, timeout: const Timeout(Duration(minutes: 8)));
    testWidgets('large font 1.3x customer: $lang 360x800', (t) async {
      await _runScreens(t, _largeFontCustomerScreens(), lang, 360, 800, 2, textScale: 1.3);
    }, timeout: const Timeout(Duration(minutes: 8)));
  }
  testWidgets('large font 1.5x worker/onboarding/auth/help: en 360x800', (t) async {
    await _runScreens(t, _largeFontWorkerScreens(), 'en', 360, 800, 2, textScale: 1.5);
  }, timeout: const Timeout(Duration(minutes: 8)));

  // ---- feat1 screens: estimate card, urgent toggle / badge / countdown / lapsed banner, customer chip, expected range on Finding
  for (final lang in const ['en', 'hi']) {
    for (final (w, h, dpr) in sizes) {
      testWidgets('feat1 screens: $lang ${w.toInt()}x${h.toInt()}', (t) async {
        await _runScreens(t, _feat1Screens(), lang, w, h, dpr);
      }, timeout: const Timeout(Duration(minutes: 6)));
    }
    testWidgets('feat1 screens large font 1.3x: $lang 360x800', (t) async {
      await _runScreens(t, _feat1Screens(), lang, 360, 800, 2, textScale: 1.3);
    }, timeout: const Timeout(Duration(minutes: 6)));
  }

  // ---- imp1 screens: edit job, offline banner, notification prefs, bookings search, compare quotes
  for (final lang in const ['en', 'hi']) {
    for (final (w, h, dpr) in sizes) {
      testWidgets('imp1 screens: $lang ${w.toInt()}x${h.toInt()}', (t) async {
        await _runScreens(t, _imp1Screens(), lang, w, h, dpr);
      }, timeout: const Timeout(Duration(minutes: 6)));
    }
    testWidgets('imp1 screens large font 1.3x: $lang 360x800', (t) async {
      await _runScreens(t, _imp1Screens(), lang, 360, 800, 2, textScale: 1.3);
    }, timeout: const Timeout(Duration(minutes: 6)));
  }

  // ---- imp2: feed filters + sort, hide / undo, saved jobs, earnings insights, first-run walkthrough
  for (final lang in const ['en', 'hi']) {
    for (final (w, h, dpr) in sizes) {
      testWidgets('imp2 screens: $lang ${w.toInt()}x${h.toInt()}', (t) async {
        await _runScreens(t, _imp2Screens(), lang, w, h, dpr);
      }, timeout: const Timeout(Duration(minutes: 8)));
    }
    testWidgets('imp2 screens large font 1.3x: $lang 360x800', (t) async {
      await _runScreens(t, _imp2Screens(), lang, 360, 800, 2, textScale: 1.3);
    }, timeout: const Timeout(Duration(minutes: 8)));
  }

  // ---- AI job summaries: review card, worker detail + feed card, customer card
  for (final lang in const ['en', 'hi']) {
    for (final (w, h, dpr) in sizes) {
      testWidgets('ai summary screens: $lang ${w.toInt()}x${h.toInt()}', (t) async {
        await _runScreens(t, _aiScreens(), lang, w, h, dpr);
      }, timeout: const Timeout(Duration(minutes: 6)));
    }
    testWidgets('ai summary screens large font 1.3x: $lang 360x800', (t) async {
      await _runScreens(t, _aiScreens(), lang, 360, 800, 2, textScale: 1.3);
    }, timeout: const Timeout(Duration(minutes: 6)));
  }
}
