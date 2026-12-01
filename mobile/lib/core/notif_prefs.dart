import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';

/// The signed-in user's notification preferences: which categories may make a system notification and the quiet hours
/// (no sound; the notification centre still lists everything). The server applies the same rules to push; this copy
/// applies them to the local notifications the app raises itself (see sync.dart). Cached on the phone so the rules
/// hold before the first reply from the server.
class NotifPrefs extends ChangeNotifier {
  NotifPrefs._();
  static final instance = NotifPrefs._();
  static const _key = 'notif_prefs_v1';

  static const categories = ['quotes', 'work', 'payments', 'messages', 'offers'];

  /// Same grouping as the backend (domain/notify.py CATEGORY_OF): everything not listed is "work".
  static String categoryOf(String kind) => switch (kind) {
        'new_quote' || 'quote_accepted' || 'direct_request' || 'job_edited' => 'quotes',
        'payment_held' || 'payment_released' || 'payout_paid' || 'payment_failed' || 'refund_done' => 'payments',
        'chat_message' => 'messages',
        'referral_reward' => 'offers',
        _ => 'work',
      };

  Map<String, bool> on = {for (final c in categories) c: true};
  bool quietOn = false;
  String quietStart = '22:00', quietEnd = '07:00';

  bool allows(String kind) => on[categoryOf(kind)] ?? true;

  static int _minutes(String hhmm) {
    final p = hhmm.split(':');
    return (int.tryParse(p[0]) ?? 0) * 60 + (int.tryParse(p.length > 1 ? p[1] : '0') ?? 0);
  }

  /// Quiet hours cover [start, end); a window across midnight (22:00-07:00) is handled.
  bool quietNow([DateTime? at]) => quietAt(quietOn, quietStart, quietEnd, at ?? DateTime.now());

  static bool quietAt(bool enabled, String start, String end, DateTime at) {
    if (!enabled) return false;
    final now = at.hour * 60 + at.minute, a = _minutes(start), b = _minutes(end);
    if (a == b) return false;
    return a < b ? (now >= a && now < b) : (now >= a || now < b);
  }

  void apply(Json p) {
    final c = (p['categories'] as Map?)?.cast<String, dynamic>() ?? const {};
    on = {for (final k in categories) k: c[k] != false};
    final q = (p['quiet'] as Map?)?.cast<String, dynamic>() ?? const {};
    quietOn = q['enabled'] == true;
    quietStart = (q['start'] as String?) ?? '22:00';
    quietEnd = (q['end'] as String?) ?? '07:00';
    notifyListeners();
  }

  Json toJson() => {'categories': on, 'quiet': {'enabled': quietOn, 'start': quietStart, 'end': quietEnd}};

  /// Cached copy first, then the server's. Never throws.
  Future<void> load(Api api) async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_key);
      if (raw != null) apply((jsonDecode(raw) as Map).cast<String, dynamic>());
    } catch (_) {}
    try {
      apply(await api.notificationPrefs());
      await _cache();
    } catch (_) {/* keep the cached one */}
  }

  /// Save a change: applied here at once (the screen feels instant), then sent; a failure is rethrown so the screen can undo.
  Future<void> save(Api api, {Map<String, bool>? cats, Json? quiet}) async {
    final before = toJson();
    apply({'categories': {...on, ...?cats}, 'quiet': quiet ?? (before['quiet'] as Map)});
    try {
      apply(await api.setNotificationPrefs(categories: cats, quiet: quiet));
      await _cache();
    } catch (_) {
      apply(before);
      rethrow;
    }
  }

  Future<void> _cache() async => (await SharedPreferences.getInstance()).setString(_key, jsonEncode(toJson()));

  /// Sign-out / account switch: the next account starts from its own server copy.
  void clear() {
    on = {for (final c in categories) c: true};
    quietOn = false;
    quietStart = '22:00';
    quietEnd = '07:00';
    notifyListeners();
  }
}
