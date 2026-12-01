import 'dart:async';

import 'package:flutter/foundation.dart';

import 'outbox.dart';

/// Is the app talking to the server? No plugin: it learns from the calls the app makes anyway.
///
///  * Every API call reports in ([reportOk] / [reportFailure]). A reply from the server, even an error, means "online";
///    only a call that never reached it (timeout, no route) counts as a failure.
///  * Two failures in a row flip to offline (one flaky request never shows the banner). [reportFailure] with
///    `strong: true` (an action that had to be queued in the [Outbox]) flips at once.
///  * While offline a light probe runs every [retryEvery] (a cheap API call); the first answer flips back to online,
///    flushes the Outbox and shows "Back online · N actions sent" for [backOnlineFor].
///  * The state only changes through those two edges, so the banner cannot flicker between them.
class ConnectivityMonitor extends ChangeNotifier {
  ConnectivityMonitor._();
  static final instance = ConnectivityMonitor._();

  static const retryEvery = Duration(seconds: 8);
  static const backOnlineFor = Duration(seconds: 4);

  bool _offline = false;
  int _failures = 0;
  int _peakPending = 0;
  int? _sentOnReturn; // non-null while the "Back online" confirmation is shown
  Timer? _probeTimer, _hideTimer;
  Future<void> Function()? _probe;

  /// Tests / demo: no timers, no probe (the caller flips the state by hand).
  @visibleForTesting
  bool autoProbe = true;

  bool get offline => _offline;

  /// Actions waiting in the Outbox (shown on the banner while offline).
  int get pending => Outbox.instance.pending;

  /// Set for a few seconds after the connection came back: how many queued actions were sent. Null = nothing to show.
  int? get backOnlineSent => _sentOnReturn;

  /// A cheap authenticated call (e.g. unread count). Its failure or success is reported by the Api itself.
  void attach(Future<void> Function() probe) => _probe = probe;

  void reportOk() {
    _failures = 0;
    if (_offline) unawaited(_wentOnline());
  }

  void reportFailure({bool strong = false}) {
    _failures = strong ? 2 : _failures + 1;
    if (!_offline && _failures >= 2) {
      _offline = true;
      _sentOnReturn = null;
      _hideTimer?.cancel();
      _peakPending = pending;
      Outbox.instance.addListener(_trackPending);
      notifyListeners();
      _startProbe();
    }
  }

  void _trackPending() {
    final p = pending;
    if (p > _peakPending) _peakPending = p;
    if (_offline) notifyListeners(); // the count on the banner follows the queue
  }

  void _startProbe() {
    _probeTimer?.cancel();
    if (!autoProbe) return;
    _probeTimer = Timer.periodic(retryEvery, (_) async {
      final p = _probe;
      if (p == null) return;
      try {
        await p();
      } catch (_) {/* the Api reports ok / failure itself */}
    });
  }

  Future<void> _wentOnline() async {
    _offline = false;
    _probeTimer?.cancel();
    _probeTimer = null;
    final peak = _peakPending > pending ? _peakPending : pending;
    notifyListeners();
    // send what was waiting, then say how many went out
    try {
      await Outbox.instance.flush();
    } catch (_) {}
    Outbox.instance.removeListener(_trackPending);
    final sent = (peak - pending).clamp(0, 999);
    _sentOnReturn = sent;
    _peakPending = 0;
    notifyListeners();
    _hideTimer?.cancel();
    if (autoProbe) {
      _hideTimer = Timer(backOnlineFor, () {
        _sentOnReturn = null;
        notifyListeners();
      });
    }
  }

  /// Tests: back to a clean "online, nothing to show".
  @visibleForTesting
  void reset() {
    _probeTimer?.cancel();
    _hideTimer?.cancel();
    _probeTimer = _hideTimer = null;
    Outbox.instance.removeListener(_trackPending);
    _offline = false;
    _failures = 0;
    _peakPending = 0;
    _sentOnReturn = null;
    notifyListeners();
  }

  /// Tests: hide the "Back online" line without waiting for the timer.
  @visibleForTesting
  void dismissBackOnline() {
    _sentOnReturn = null;
    notifyListeners();
  }
}
