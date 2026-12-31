import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/refix_widgets.dart';

/// Worker actions on a re-fix request (home card + assignment screen): "Choose a time" (or move an agreed time once)
/// and "Can't do it". True when something was sent (the caller reloads).
Future<bool> chooseRefixTime(BuildContext context, AppState state, Json a, {bool reschedule = false}) async {
  final l = L.of(context);
  final rf = (a['refix'] as Map?) ?? const {};
  final customer = ((a['customer_name'] as String?) ?? '').split(' ').first;
  final pick = await showRefixTimeSheet(context, refix: rf, customerName: customer);
  if (pick == null || !context.mounted) return false;
  try {
    final id = a['id'] as String;
    if (reschedule) {
      await state.api.rescheduleRefix(id, day: pick.day, slot: pick.slot, time: pick.time);
    } else {
      await state.api.proposeRefixTime(id, day: pick.day, slot: pick.slot, time: pick.time);
    }
    if (context.mounted) _snack(context, l.rfSentSnack(customer), BC.money);
    return true;
  } catch (e) {
    if (context.mounted) showError(context, e);
    return false;
  }
}

Future<bool> declineRefixRequest(BuildContext context, AppState state, Json a) async {
  final l = L.of(context);
  final r = await showRefixDeclineSheet(context);
  if (r == null || !context.mounted) return false;
  try {
    await state.api.declineRefix(a['id'] as String, reason: r.$1, note: r.$2);
    if (context.mounted) _snack(context, l.rfDeclinedSnack, BC.ink);
    return true;
  } catch (e) {
    if (context.mounted) showError(context, e);
    return false;
  }
}

void _snack(BuildContext context, String text, Color color) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(backgroundColor: color, content: Text(text, style: const TextStyle(fontSize: 15, height: 1.4, color: Colors.white))));
}
