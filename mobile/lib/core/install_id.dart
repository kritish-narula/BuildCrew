import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// A random id made on first launch and kept on this install. Sent at sign-up so one phone can use only one referral code
/// (the server compares it to the referrer's). It is not an advertising id and carries no personal data.
Future<String> installId() async {
  final p = await SharedPreferences.getInstance();
  var id = p.getString('install_id');
  if (id == null || id.isEmpty) {
    final r = Random.secure();
    id = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    await p.setString('install_id', id);
  }
  return id;
}
