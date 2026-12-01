import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'config.dart';
import 'connectivity.dart';
import 'notif_prefs.dart';
import 'notifier.dart';
import 'demo_api.dart';
import 'push_client.dart';
import 'sync.dart';

/// App-wide session state. Drives routing (see router.dart): language → role → phone/OTP → home.
///
/// Security: the auth token lives in Android Keystore-backed secure storage (never in plain
/// SharedPreferences), and the manifest disables cloud backup so it can't be restored elsewhere.
class AppState extends ChangeNotifier {
  AppState._(this._prefs, this.api);

  static const _secure = FlutterSecureStorage(aOptions: AndroidOptions(encryptedSharedPreferences: true));
  final SharedPreferences _prefs;
  final Api api;

  /// ONE change-feed poller for the signed-in session (see sync.dart). Started on sign-in / app launch with a session.
  late final SyncService sync = SyncService(api);

  String? language; // null until S1 is done
  String? roleIntent; // chosen on the role screen, used only when registering a new number
  String? token;
  SessionUser? user;
  String? pendingPhone;

  /// First-run walkthroughs already shown on this phone (`worker`, `customer`, `contractor`). Read synchronously by the router gate.
  final Set<String> introSeen = {};

  /// Which walkthrough the signed-in user gets: `worker`, `customer` or `contractor`; null for admins / signed out.
  String? get introKind => switch (user?.role) {
        'worker' => 'worker',
        'customer' => user!.isContractor ? 'contractor' : 'customer',
        _ => null,
      };

  Future<void> markIntroSeen(String kind) async {
    if (!introSeen.add(kind)) return;
    await _prefs.setStringList('intro_seen', introSeen.toList());
    notifyListeners();
  }

  bool get loggedIn => token != null && user != null;
  bool get isDemo => AppConfig.isDemo;

  static Future<AppState> load() async {
    final prefs = await SharedPreferences.getInstance();
    final s = AppState._(prefs, Api.create());
    s.language = prefs.getString('language');
    s.roleIntent = prefs.getString('roleIntent');
    s.introSeen.addAll(prefs.getStringList('intro_seen') ?? const []);
    try {
      s.token = await _secure.read(key: 'token');
      final u = await _secure.read(key: 'user');
      if (u != null) s.user = SessionUser.fromJson(jsonDecode(u) as Map<String, dynamic>);
    } catch (_) {
      // Keystore can be wiped (e.g. lock-screen change on some OEMs) → just log in again.
      s.token = null;
      s.user = null;
    }
    // Phase-1 demo sessions used a token the new demo backend can't resolve → log in again.
    if (AppConfig.isDemo && s.token != null && !s.token!.startsWith('demo:')) {
      s.token = null;
      s.user = null;
    }
    // Sessions saved before contractor accounts existed carry no customer type -> log in again.
    if (AppConfig.isDemo && s.user != null && s.user!.role == 'customer' && s.user!.customerType == null) {
      s.token = null;
      s.user = null;
    }
    s.api.token = s.token;
    s.api.language = s.language ?? 'hi';
    if (s.loggedIn) s._startSync();
    return s;
  }

  Future<void> setLanguage(String code) async {
    language = code;
    api.language = code;
    await _prefs.setString('language', code);
    notifyListeners();
    if (loggedIn) {
      try {
        user = await api.setLanguage(code); // server-side SMS/errors switch too
        await _secure.write(key: 'user', value: jsonEncode(user!.toJson()));
      } catch (_) {/* retried next launch; UI already switched */}
    }
  }

  Future<void> setRoleIntent(String role) async {
    roleIntent = role;
    await _prefs.setString('roleIntent', role);
    notifyListeners();
  }

  /// Refresh the cached user after a profile change (e.g. KYC level 1 sets name + level).
  Future<void> updateUser({String? name, int? kycLevel, String? orgName}) async {
    final u = user;
    if (u == null) return;
    user = SessionUser(id: u.id, phone: u.phone, role: u.role, language: u.language, name: name ?? u.name, kycLevel: kycLevel ?? u.kycLevel,
        customerType: u.customerType, orgName: orgName ?? u.orgName);
    await _secure.write(key: 'user', value: jsonEncode(user!.toJson()));
    notifyListeners();
  }

  Future<void> signIn(AuthResult r) async {
    token = r.token;
    user = r.user;
    api.token = token;
    await _secure.write(key: 'token', value: token);
    await _secure.write(key: 'user', value: jsonEncode(user!.toJson()));
    _startSync();
    notifyListeners();
  }

  void _startSync() {
    sync.stop(); // a fresh baseline for this account
    sync.start();
    ConnectivityMonitor.instance.attach(() => api.unreadNotifications()); // the offline probe: any cheap authenticated call
    NotifPrefs.instance.load(api); // local notifications honour the same categories + quiet hours as push
    AppNotifier.instance.requestPermission(); // Android 13+: asks once; the OS never re-prompts after a refusal
    PushClient.token().then((t) {
      if (t != null) api.registerPushToken(t).catchError((_) {});
    });
  }

  /// Demo/presentation helper: jump straight into another sample account (no OTP screen).
  Future<void> switchAccount(String phone) async {
    final r = await api.verifyOtp(phone, '123456', role: phone.startsWith('91') ? 'customer' : 'worker', lang: language ?? 'hi');
    await signIn(r);
  }

  /// Demo only: wipe local sample data and start fresh.
  Future<void> resetDemo() async {
    final a = api;
    if (a is DemoApi) await a.reset();
    await signOut();
  }

  Future<void> signOut() async {
    sync.stop();
    NotifPrefs.instance.clear();
    token = null;
    user = null;
    api.token = null;
    await _secure.delete(key: 'token');
    await _secure.delete(key: 'user');
    notifyListeners();
  }
}
