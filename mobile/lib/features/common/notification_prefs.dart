import 'package:flutter/material.dart';

import '../../core/app_state.dart';
import '../../core/notif_prefs.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';

/// Profile -> Notifications: one switch per category, plus quiet hours (no sound; everything still lands in the
/// notification centre). Saved on the server (it decides about push) and kept on the phone (local notifications).
class NotificationPrefsScreen extends StatefulWidget {
  const NotificationPrefsScreen({super.key, required this.state});
  final AppState state;
  @override
  State<NotificationPrefsScreen> createState() => _NotificationPrefsScreenState();
}

class _NotificationPrefsScreenState extends State<NotificationPrefsScreen> {
  NotifPrefs get _p => NotifPrefs.instance;

  @override
  void initState() {
    super.initState();
    _p.load(widget.state.api); // refresh from the server (the cached copy shows first)
  }

  Future<void> _save({Map<String, bool>? cats, Map<String, dynamic>? quiet}) async {
    try {
      await _p.save(widget.state.api, cats: cats, quiet: quiet);
    } catch (e) {
      if (mounted) showError(context, e); // the switch jumps back
    }
  }

  TimeOfDay _t(String hhmm) {
    final p = hhmm.split(':');
    return TimeOfDay(hour: int.tryParse(p[0]) ?? 0, minute: int.tryParse(p.length > 1 ? p[1] : '0') ?? 0);
  }

  String _hhmm(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  Future<void> _pick({required bool start}) async {
    final t = await showTimePicker(context: context, initialTime: _t(start ? _p.quietStart : _p.quietEnd));
    if (t == null || !mounted) return;
    await _save(quiet: {'enabled': _p.quietOn, 'start': start ? _hhmm(t) : _p.quietStart, 'end': start ? _p.quietEnd : _hhmm(t)});
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final rows = <(String, IconData, Color, String, String)>[
      ('quotes', Icons.request_quote_outlined, BC.money, l.imp1CatQuotes, l.imp1CatQuotesSub),
      ('work', Icons.construction_rounded, BC.info, l.imp1CatWork, l.imp1CatWorkSub),
      ('payments', Icons.account_balance_wallet_outlined, BC.brand, l.imp1CatPayments, l.imp1CatPaymentsSub),
      ('messages', Icons.chat_bubble_outline_rounded, const Color(0xFF128C7E), l.imp1CatMessages, l.imp1CatMessagesSub),
      ('offers', Icons.card_giftcard_rounded, BC.pendingInk, l.imp1CatOffers, l.imp1CatOffersSub),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(l.imp1NotifPrefs)),
      body: ListenableBuilder(
        listenable: _p,
        builder: (ctx, _) => ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 32), children: [
          Padding(padding: const EdgeInsets.fromLTRB(2, 4, 2, 10), child: Text(l.imp1NotifPrefsIntro, style: BC.subtle)),
          for (final (code, icon, color, title, sub) in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: AppCard(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: SwitchListTile(
                  key: ValueKey('pref_$code'),
                  value: _p.on[code] ?? true,
                  onChanged: (v) => _save(cats: {code: v}),
                  secondary: IconBadge(icon, color: color, size: 40),
                  title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text(sub, maxLines: 3, overflow: TextOverflow.ellipsis),
                ),
              ),
            ),
          const SizedBox(height: 6),
          Padding(padding: const EdgeInsets.fromLTRB(2, 6, 2, 8), child: Text(l.imp1QuietTitle, style: context.tt.titleLarge)),
          AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Column(children: [
              SwitchListTile(
                key: const ValueKey('pref_quiet'),
                value: _p.quietOn,
                onChanged: (v) => _save(quiet: {'enabled': v, 'start': _p.quietStart, 'end': _p.quietEnd}),
                secondary: const IconBadge(Icons.bedtime_outlined, color: BC.inkSoft, size: 40),
                title: Text(l.imp1QuietSwitch, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text(l.imp1QuietSub(_t(_p.quietStart).format(context), _t(_p.quietEnd).format(context)), maxLines: 4, overflow: TextOverflow.ellipsis),
              ),
              if (_p.quietOn) ...[
                const Divider(height: 1),
                ListTile(
                  key: const ValueKey('quietFrom'),
                  leading: const Icon(Icons.nights_stay_outlined, color: BC.inkSoft),
                  title: Text(l.imp1QuietFrom, maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: Text(_t(_p.quietStart).format(context), style: context.tt.titleMedium),
                  onTap: () => _pick(start: true),
                ),
                ListTile(
                  key: const ValueKey('quietTo'),
                  leading: const Icon(Icons.wb_sunny_outlined, color: BC.inkSoft),
                  title: Text(l.imp1QuietTo, maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: Text(_t(_p.quietEnd).format(context), style: context.tt.titleMedium),
                  onTap: () => _pick(start: false),
                ),
              ],
            ]),
          ),
          const SizedBox(height: 12),
          InfoBanner(icon: Icons.inbox_rounded, color: BC.info, text: l.imp1NotifPrefsInbox),
        ]),
      ),
    );
  }
}
