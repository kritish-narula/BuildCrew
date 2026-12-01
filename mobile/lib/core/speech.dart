import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_tts/flutter_tts.dart';

/// Text-to-speech engine behind [AudioFocus]. Tests inject a fake.
abstract class TtsEngine {
  /// Starts speaking; returns false when the phone lacks the language (fell back to Hindi) or failed.
  /// [cancelled] turns true if the speech was stopped while the engine was still preparing.
  Future<bool> speak(String text, String lang, bool Function() cancelled);
  Future<void> stop();

  /// Set by [AudioFocus]: called when the engine finishes / is cancelled / errors.
  VoidCallback? onFinished;
}

class FlutterTtsEngine extends TtsEngine {
  FlutterTts? _t;
  FlutterTts get _tts => _t ??= (FlutterTts()
    ..setCompletionHandler(() => onFinished?.call())
    ..setErrorHandler((_) => onFinished?.call()));

  static const _locales = {
    'hi': 'hi-IN', 'bn': 'bn-IN', 'te': 'te-IN', 'mr': 'mr-IN', 'ta': 'ta-IN', 'gu': 'gu-IN',
    'kn': 'kn-IN', 'ml': 'ml-IN', 'or': 'or-IN', 'pa': 'pa-IN', 'as': 'as-IN', 'en': 'en-IN', 'en_IN': 'en-IN',
  };

  @override
  Future<bool> speak(String text, String lang, bool Function() cancelled) async {
    try {
      await _tts.stop();
      final locale = _locales[lang] ?? 'hi-IN';
      final ok = await _tts.isLanguageAvailable(locale);
      if (cancelled()) return false;
      await _tts.setLanguage(ok == true ? locale : 'hi-IN');
      await _tts.setSpeechRate(0.45); // slower than default — clearer for first-time users
      if (cancelled()) return false;
      await _tts.speak(text);
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _tts.stop();
    } catch (_) {}
  }
}

/// Handle for a delayed auto-read; cancel it from `dispose` so it never starts after the user left.
class AutoRead {
  bool cancelled = false;
  void cancel() => cancelled = true;

  /// cancel() + silence it if it already started (call from `dispose`).
  void stop() {
    cancelled = true;
    AudioFocus.instance.release(this);
  }
}

/// The single owner of everything audible: read-aloud (TTS) and voice-note playback.
/// Only ONE source is active at a time. [stopAll] is called on route push/pop/replace/remove,
/// tab change and app pause (see [AudioNavObserver], [AudioFocus.bindLifecycle]); widgets show
/// their playing state by listening to this notifier, so icons reset when audio is stopped elsewhere.
class AudioFocus extends ChangeNotifier {
  static final instance = AudioFocus._();

  TtsEngine _engine = FlutterTtsEngine();
  TtsEngine get engine => _engine;
  set engine(TtsEngine e) {
    _engine = e;
    e.onFinished = _onEngineDone;
  }

  Object? _owner; // who is audible right now (a widget State, or any value with ==)
  bool _isTts = false;
  VoidCallback? _stopPlayer;
  int _epoch = 0;

  /// Bumped on every stop: delayed work captured an older value must not start.
  int get epoch => _epoch;
  Object? get owner => _owner;
  bool get active => _owner != null;
  bool isActive(Object owner) => _owner == owner;
  bool isSpeaking(Object owner) => _isTts && _owner == owner;

  /// Test hook: replaces the engine and clears state.
  @visibleForTesting
  void resetForTest(TtsEngine e) {
    engine = e;
    _owner = null;
    _isTts = false;
    _stopPlayer = null;
    _epoch = 0;
  }

  /// Listeners call setState: never notify while the tree is building / being torn down (dispose).
  bool _pending = false;
  void _notify() {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle || phase == SchedulerPhase.postFrameCallbacks) {
      notifyListeners();
      return;
    }
    if (_pending) return;
    _pending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      notifyListeners();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _onEngineDone() {
    if (_isTts && _owner != null) {
      _owner = null;
      _isTts = false;
      _notify();
    }
  }

  AudioFocus._() {
    _engine.onFinished = _onEngineDone;
  }

  /// Speaks [text] for [owner]. Tapping the same owner again while it speaks stops it (toggle).
  /// Starting speech first silences any other speech or voice note.
  Future<bool> speak(String text, String lang, {Object? owner, bool toggle = false}) async {
    final who = owner ?? text;
    if (toggle && isSpeaking(who)) {
      await stopAll();
      return true;
    }
    _silenceOthers();
    final myEpoch = ++_epoch;
    _owner = who;
    _isTts = true;
    _notify();
    final ok = await engine.speak(text, lang, () => _epoch != myEpoch);
    // Stopped while the engine was starting (user left): make sure nothing talks.
    if (_epoch != myEpoch && _owner == null) await engine.stop();
    return ok;
  }

  /// Voice-note players call this when they start; [stop] pauses them. Silences TTS and other players.
  void claimPlayer(Object owner, VoidCallback stop) {
    if (_owner != owner) _silenceOthers();
    _epoch++;
    _owner = owner;
    _isTts = false;
    _stopPlayer = stop;
    _notify();
  }

  /// A player stopped on its own (finished / paused by the user / disposed).
  void releasePlayer(Object owner) {
    if (_owner == owner && !_isTts) {
      _owner = null;
      _stopPlayer = null;
      _notify();
    }
  }

  /// A widget going away: stop only if it is the one making noise.
  void release(Object owner) {
    if (_owner == owner) {
      stopAll();
    }
  }

  void _silenceOthers() {
    final p = _stopPlayer;
    _stopPlayer = null;
    p?.call();
    if (_isTts) engine.stop();
    _isTts = false;
    _owner = null;
  }

  /// Stops speech and pauses any voice note. Safe to call anytime.
  Future<void> stopAll() async {
    _epoch++;
    final wasActive = _owner != null;
    final p = _stopPlayer;
    _stopPlayer = null;
    _owner = null;
    _isTts = false;
    p?.call();
    // Always tell the engine: a speech that is still starting is cancelled too.
    await engine.stop();
    if (wasActive) _notify();
  }

  // ---------------------------------------------------------------- app lifecycle
  _LifecycleHook? _hook;

  /// Registers once: app paused / inactive / hidden / detached (incl. screen lock) stops all audio.
  void bindLifecycle() {
    if (_hook != null) return;
    _hook = _LifecycleHook(this);
    WidgetsBinding.instance.addObserver(_hook!);
  }

  @visibleForTesting
  void unbindLifecycle() {
    final h = _hook;
    if (h != null) WidgetsBinding.instance.removeObserver(h);
    _hook = null;
  }
}

class _LifecycleHook with WidgetsBindingObserver {
  _LifecycleHook(this.focus);
  final AudioFocus focus;
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) focus.stopAll();
  }
}

/// Register on the router / root navigator: any push, pop, replace or remove silences audio, so
/// nothing keeps talking after the screen, sheet or dialog that started it is gone.
class AudioNavObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => AudioFocus.instance.stopAll();
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => AudioFocus.instance.stopAll();
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => AudioFocus.instance.stopAll();
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => AudioFocus.instance.stopAll();
}

/// Back-compat shim for one-off "say this" taps (history rows, voice-help answer).
class Speaker {
  Speaker._();
  static final instance = Speaker._();
  Future<bool> say(String text, String lang, {Object? owner}) => AudioFocus.instance.speak(text, lang, owner: owner, toggle: true);
  Future<void> stop() => AudioFocus.instance.stopAll();
}
