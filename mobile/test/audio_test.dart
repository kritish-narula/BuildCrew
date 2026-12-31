import 'package:buildcrew/core/speech.dart';
import 'package:buildcrew/l10n/gen/app_localizations.dart';
import 'package:buildcrew/widgets/common.dart';
import 'package:buildcrew/widgets/media.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Audio must stop when the user leaves (pop / push / tab / lock) and only one source may play at a time.
class FakeTts extends TtsEngine {
  final spoken = <String>[];
  int stops = 0;
  bool speaking = false;

  @override
  Future<bool> speak(String text, String lang, bool Function() cancelled) async {
    if (cancelled()) return false;
    spoken.add(text);
    speaking = true;
    return true;
  }

  @override
  Future<void> stop() async {
    stops++;
    speaking = false;
  }

  void finish() {
    speaking = false;
    onFinished?.call();
  }
}

Widget _app(Widget home) => MaterialApp(
      navigatorObservers: [AudioNavObserver()],
      localizationsDelegates: L.localizationsDelegates,
      supportedLocales: L.supportedLocales,
      locale: const Locale('en'),
      home: home,
    );

Future<void> _settle(WidgetTester t) => t.pump(const Duration(milliseconds: 300));

Finder get _speakingIcon => find.byIcon(Icons.graphic_eq);
Finder get _idleIcon => find.byIcon(Icons.volume_up_rounded);

class _Home extends StatelessWidget {
  const _Home({this.second});
  final Widget? second;
  @override
  Widget build(BuildContext context) => Scaffold(
        body: Column(children: [
          const SpeakButton(text: 'hello', lang: 'en'),
          TextButton(
            key: const ValueKey('go'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => second ?? const Scaffold(body: Text('second')))),
            child: const Text('go'),
          ),
        ]),
      );
}

void main() {
  late FakeTts tts;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ReadAloud.ensureLoaded(); // load once (real async) so it never overwrites the switch inside a test
    tts = FakeTts();
    AudioFocus.instance.resetForTest(tts);
    ReadAloud.enabled.value = true;
  });

  testWidgets('tap toggles: second tap stops and the icon resets', (t) async {
    await t.pumpWidget(_app(const _Home()));
    await t.tap(find.byType(SpeakButton));
    await _settle(t);
    expect(tts.spoken, ['hello']);
    expect(tts.speaking, isTrue);
    expect(_speakingIcon, findsOneWidget);

    await t.tap(find.byType(SpeakButton));
    await _settle(t);
    expect(tts.speaking, isFalse);
    expect(_idleIcon, findsOneWidget);
    expect(tts.spoken, ['hello'], reason: 'second tap must not start a new speech');
  });

  testWidgets('engine finishing resets the icon', (t) async {
    await t.pumpWidget(_app(const _Home()));
    await t.tap(find.byType(SpeakButton));
    await _settle(t);
    expect(_speakingIcon, findsOneWidget);
    tts.finish();
    await _settle(t);
    expect(_idleIcon, findsOneWidget);
  });

  testWidgets('pushing another screen stops speech', (t) async {
    await t.pumpWidget(_app(const _Home()));
    await t.tap(find.byType(SpeakButton));
    await _settle(t);
    expect(tts.speaking, isTrue);
    await t.tap(find.byKey(const ValueKey('go')));
    await t.pumpAndSettle();
    expect(tts.speaking, isFalse);
    expect(find.text('second'), findsOneWidget);
  });

  testWidgets('popping the screen that started speech stops it', (t) async {
    await t.pumpWidget(_app(const _Home(second: Scaffold(body: SpeakButton(text: 'second page', lang: 'en')))));
    await t.tap(find.byKey(const ValueKey('go')));
    await t.pumpAndSettle();
    await t.tap(find.byType(SpeakButton));
    await _settle(t);
    expect(tts.speaking, isTrue);
    final nav = t.state<NavigatorState>(find.byType(Navigator));
    nav.pop();
    await t.pumpAndSettle();
    expect(tts.speaking, isFalse);
    expect(AudioFocus.instance.active, isFalse);
  });

  testWidgets('closing a bottom sheet that was speaking stops it', (t) async {
    await t.pumpWidget(_app(Builder(
      builder: (ctx) => Scaffold(
        body: TextButton(
          key: const ValueKey('sheet'),
          onPressed: () => showModalBottomSheet<void>(context: ctx, builder: (_) => const SizedBox(height: 200, child: Center(child: SpeakButton(text: 'in sheet', lang: 'en')))),
          child: const Text('open'),
        ),
      ),
    )));
    await t.tap(find.byKey(const ValueKey('sheet')));
    await t.pumpAndSettle();
    await t.tap(find.byType(SpeakButton));
    await _settle(t);
    expect(tts.speaking, isTrue);
    await t.tapAt(const Offset(10, 10)); // scrim → dismiss
    await t.pumpAndSettle();
    expect(tts.speaking, isFalse);
  });

  testWidgets('switching bottom tab stops speech', (t) async {
    // Same wiring as WorkerShell / CustomerShell: onDestinationSelected -> AudioFocus.stopAll().
    int tab = 0;
    await t.pumpWidget(_app(StatefulBuilder(
      builder: (ctx, set) => Scaffold(
        body: IndexedStack(index: tab, children: const [SpeakButton(text: 'tab one', lang: 'en'), SizedBox()]),
        bottomNavigationBar: NavigationBar(
          selectedIndex: tab,
          onDestinationSelected: (i) {
            AudioFocus.instance.stopAll();
            set(() => tab = i);
          },
          destinations: const [NavigationDestination(icon: Icon(Icons.home), label: 'A'), NavigationDestination(icon: Icon(Icons.person), label: 'B')],
        ),
      ),
    )));
    await t.tap(find.byType(SpeakButton));
    await _settle(t);
    expect(tts.speaking, isTrue);
    await t.tap(find.text('B'));
    await _settle(t);
    expect(tts.speaking, isFalse);
  });

  testWidgets('app lifecycle pause / inactive / lock stops speech', (t) async {
    AudioFocus.instance.bindLifecycle();
    addTearDown(AudioFocus.instance.unbindLifecycle);
    await t.pumpWidget(_app(const _Home()));
    await t.tap(find.byType(SpeakButton));
    await _settle(t);
    expect(tts.speaking, isTrue);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await _settle(t);
    expect(tts.speaking, isFalse);
    expect(_idleIcon, findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('removing the speaking widget stops speech (dispose)', (t) async {
    var show = true;
    await t.pumpWidget(_app(StatefulBuilder(
      builder: (ctx, set) => Scaffold(
        body: Column(children: [
          if (show) const SpeakButton(text: 'bye', lang: 'en'),
          TextButton(key: const ValueKey('hide'), onPressed: () => set(() => show = false), child: const Text('hide')),
        ]),
      ),
    )));
    await t.tap(find.byType(SpeakButton));
    await _settle(t);
    expect(tts.speaking, isTrue);
    await t.tap(find.byKey(const ValueKey('hide')));
    await _settle(t);
    expect(tts.speaking, isFalse);
  });

  testWidgets('only one audio source at a time: speech A -> speech B -> voice note -> speech', (t) async {
    await t.pumpWidget(_app(const Scaffold(
      body: Column(children: [SpeakButton(text: 'A', lang: 'en'), SpeakButton(text: 'B', lang: 'en')]),
    )));
    final a = find.byType(SpeakButton).at(0), b = find.byType(SpeakButton).at(1);
    await t.tap(a);
    await _settle(t);
    expect(_speakingIcon, findsOneWidget);
    await t.tap(b);
    await _settle(t);
    expect(tts.spoken, ['A', 'B']);
    expect(_speakingIcon, findsOneWidget, reason: 'A resets when B starts');
    expect(AudioFocus.instance.isActive(t.state<State>(b)), isTrue);

    // A voice note starts: speech stops.
    var paused = 0;
    final note = Object();
    AudioFocus.instance.claimPlayer(note, () => paused++);
    await _settle(t);
    expect(tts.speaking, isFalse);
    expect(_speakingIcon, findsNothing);
    expect(AudioFocus.instance.isActive(note), isTrue);

    // Speech starts again: the voice note is paused.
    await t.tap(a);
    await _settle(t);
    expect(paused, 1);
    expect(tts.speaking, isTrue);

    // Leaving also pauses a voice note.
    final note2 = Object();
    AudioFocus.instance.claimPlayer(note2, () => paused++);
    await AudioFocus.instance.stopAll();
    expect(paused, 2);
    expect(AudioFocus.instance.active, isFalse);
  });

  testWidgets('delayed auto-read is cancelled when the user leaves before it starts', (t) async {
    await t.pumpWidget(_app(const _Home()));
    // Left via navigation (observer -> stopAll bumps the epoch).
    ReadAloud.auto('auto one', 'en', delay: const Duration(seconds: 2));
    await t.tap(find.byKey(const ValueKey('go')));
    await t.pumpAndSettle();
    await t.pump(const Duration(seconds: 3));
    expect(tts.spoken, isEmpty);

    // Left via the owner's dispose (explicit cancel).
    final h = ReadAloud.auto('auto two', 'en', delay: const Duration(seconds: 2));
    h.stop();
    await t.pump(const Duration(seconds: 3));
    expect(tts.spoken, isEmpty);

    // Left via app pause.
    AudioFocus.instance.bindLifecycle();
    addTearDown(AudioFocus.instance.unbindLifecycle);
    ReadAloud.auto('auto three', 'en', delay: const Duration(seconds: 2));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await t.pump(const Duration(seconds: 3));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(tts.spoken, isEmpty);
  });

  testWidgets('auto-read still speaks when nothing interrupts it', (t) async {
    await t.pumpWidget(_app(const _Home()));
    ReadAloud.auto('auto ok', 'en', delay: const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 2));
    expect(tts.spoken, ['auto ok']);
  });

  testWidgets('auto-read respects the profile switch', (t) async {
    await t.pumpWidget(_app(const _Home()));
    ReadAloud.enabled.value = false;
    ReadAloud.auto('quiet', 'en');
    await t.pump(const Duration(seconds: 1));
    expect(tts.spoken, isEmpty);
  });

  // ---------------------------------------------------------------- fx7 audio audit
  testWidgets('fx7: auto-read never talks over a voice note the user is playing', (t) async {
    await t.pumpWidget(_app(const _Home()));
    var paused = 0;
    final note = Object();
    AudioFocus.instance.claimPlayer(note, () => paused++);
    ReadAloud.auto('job summary', 'en');
    await t.pump(const Duration(seconds: 1));
    expect(tts.spoken, isEmpty);
    expect(paused, 0, reason: 'the note keeps playing');
    expect(AudioFocus.instance.isActive(note), isTrue);
    await AudioFocus.instance.stopAll();
  });

  testWidgets('fx7: a voice note that cannot load says "tap to retry" (snackbar + retry icon), and frees the audio focus', (t) async {
    await t.pumpWidget(_app(Scaffold(
        body: Column(children: [
      AudioPlayerCard(key: const ValueKey('feedNote'), url: '', durationSec: 12, compact: true, resolveUrl: () async => null),
      AudioPlayerCard(key: const ValueKey('fullNote'), url: '', durationSec: 12, label: 'Voice note', resolveUrl: () async => null),
    ]))));
    await t.tap(find.byKey(const ValueKey('feedNote')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    final l = L.of(t.element(find.byType(Scaffold)));
    expect(find.text(l.fxAudioFailed), findsOneWidget, reason: 'a short message instead of silence');
    expect(find.byKey(const ValueKey('audioRetry')), findsOneWidget);
    expect(AudioFocus.instance.active, isFalse);
    // the big player's round play button (the card's centre is its label / progress area)
    await t.tap(find.descendant(of: find.byKey(const ValueKey('fullNote')), matching: find.byKey(const ValueKey('audioPlay'))));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('audioFailedLine')), findsOneWidget, reason: 'the full player says it inline too');
    expect(find.byKey(const ValueKey('audioRetry')), findsNWidgets(2));
    expect(AudioFocus.instance.active, isFalse);
    await t.pump(const Duration(seconds: 5)); // let the snackbar time out
    await t.pumpAndSettle();
  });
}
