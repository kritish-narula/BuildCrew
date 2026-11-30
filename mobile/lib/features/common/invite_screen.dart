import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/feat2_logic.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/feat2_widgets.dart';

/// Profile -> "Invite & earn" (both roles). Code card, WhatsApp / share-sheet buttons, the invite list with its
/// three statuses, and (until the user has done work) a field to enter someone else's code.
class InviteScreen extends StatefulWidget {
  const InviteScreen({super.key, required this.state});
  final AppState state;
  @override
  State<InviteScreen> createState() => _InviteScreenState();
}

class _InviteScreenState extends State<InviteScreen> {
  Json? _r;
  Object? _error;
  final _code = TextEditingController();
  bool _applying = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = await widget.state.api.myReferral();
      if (mounted) {
        setState(() {
          _r = r;
          _error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  String get _role => (_r?['role'] as String?) ?? widget.state.user?.role ?? 'worker';

  Future<void> _copy(L l) async {
    await Clipboard.setData(ClipboardData(text: _r!['code'] as String));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(l.f2CodeCopied)));
  }

  Future<void> _whatsapp() async {
    final text = referralMessage(code: _r!['code'] as String, role: _role);
    final uri = Uri.parse('https://wa.me/?text=${Uri.encodeComponent(text)}');
    var ok = false;
    try {
      ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!ok) await Share.share(text); // no WhatsApp installed -> the normal share sheet
  }

  Future<void> _share() => Share.share(referralMessage(code: _r!['code'] as String, role: _role));

  Future<void> _apply(L l) async {
    final code = normalizeReferralCode(_code.text);
    if (!looksLikeReferralCode(code)) {
      showFeat2Error(context, ApiException('err.referral_invalid', ''));
      return;
    }
    setState(() => _applying = true);
    try {
      await widget.state.api.applyReferral(code);
      if (!mounted) return;
      _code.clear();
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(l.f2CodeApplied)));
      await _load();
    } catch (e) {
      if (mounted) showFeat2Error(context, e);
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  (String, Color, Color, IconData) _status(L l, String s) => switch (s) {
        'reward_paid' => (l.f2StatusRewardPaid, BC.money, BC.moneySoft, Icons.paid_rounded),
        'first_job_done' => (l.f2StatusFirstJob, BC.info, BC.infoSoft, Icons.task_alt_rounded),
        _ => (l.f2StatusJoined, BC.pendingInk, BC.pendingSoft, Icons.person_add_alt_1_rounded),
      };

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final r = _r;
    return Scaffold(
      appBar: AppBar(title: Text(l.f2InviteTitle)),
      body: r == null
          ? (_error != null ? Center(child: OutlinedButton(onPressed: _load, child: Text(l.retry))) : const SkeletonList(count: 3, itemHeight: 120))
          : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [_hero(l, r), const SizedBox(height: 16), _codeCard(l, r), const SizedBox(height: 16), ..._stats(l, r), ..._list(l, r), ..._enter(l, r), ..._notes(l, r)]),
    );
  }

  Widget _hero(L l, Json r) {
    final rules = r['rules'] as Map;
    final a = '${rules['referrer_inr']}', b = '${rules['referee_inr']}';
    return Text(_role == 'worker' ? l.f2InviteHeroWorker(a) : l.f2InviteHeroCustomer(b, a), style: context.tt.bodyLarge);
  }

  Widget _codeCard(L l, Json r) => AppCard(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(l.f2YourCode, style: BC.caption),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(r['code'] as String, key: const ValueKey('refCode'), style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w800, letterSpacing: 2, color: BC.brandDark)),
              ),
            ),
            IconButton(tooltip: l.f2CopyCode, onPressed: () => _copy(l), icon: const Icon(Icons.copy_rounded), constraints: const BoxConstraints(minWidth: 48, minHeight: 48)),
          ]),
          const SizedBox(height: 12),
          PrimaryButton(key: const ValueKey('shareWhatsapp'), label: l.f2ShareWhatsapp, icon: Icons.chat_rounded, onPressed: _whatsapp),
          const SizedBox(height: 10),
          SecondaryButton(key: const ValueKey('shareOther'), label: l.f2ShareOther, icon: Icons.share_rounded, onPressed: _share),
        ]),
      );

  List<Widget> _stats(L l, Json r) {
    final n = (r['invited'] as num).toInt(), paid = (r['rewarded'] as num).toInt();
    final earned = (r['earned_inr'] as num).toInt(), credit = (r['pending_credit_inr'] as num).toInt();
    return [
      Text(l.f2InviteStats(n, paid), style: context.tt.titleMedium),
      if (earned > 0) ...[const SizedBox(height: 4), Text('${l.f2EarnedFromInvites}: ₹$earned', style: BC.subtle)],
      if (credit > 0) ...[const SizedBox(height: 4), Text(l.f2PendingCredit('₹$credit'), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: BC.money))],
      const SizedBox(height: 12),
    ];
  }

  List<Widget> _list(L l, Json r) {
    final items = ((r['items'] as List?) ?? const []).cast<Map>();
    return [
      Text(l.f2InvitedFriends, style: context.tt.titleLarge),
      const SizedBox(height: 8),
      if (items.isEmpty)
        Text(l.f2InviteNone, style: BC.subtle)
      else
        for (final it in items)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: AppCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(children: [
                Expanded(child: Text('${it['name'] ?? '—'}', maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.titleMedium)),
                const SizedBox(width: 8),
                Builder(builder: (_) {
                  final (label, fg, bg, icon) = _status(l, '${it['status']}');
                  return Flexible(child: StatusPill(label: label, color: fg, bg: bg, icon: icon));
                }),
              ]),
            ),
          ),
      const SizedBox(height: 8),
    ];
  }

  List<Widget> _enter(L l, Json r) {
    if (r['referred_by'] != null) {
      return [InfoBanner(icon: Icons.favorite_rounded, color: BC.money, text: l.f2ReferredBy('${r['referred_by']}')), const SizedBox(height: 12)];
    }
    if (r['can_apply'] != true) return const [];
    return [
      Text(l.f2EnterCode, style: context.tt.titleLarge),
      const SizedBox(height: 8),
      TextField(
        key: const ValueKey('applyCode'),
        controller: _code,
        textCapitalization: TextCapitalization.characters,
        decoration: InputDecoration(hintText: l.f2EnterCodeHint),
        onSubmitted: (_) => _apply(l),
      ),
      const SizedBox(height: 10),
      SecondaryButton(label: l.f2ApplyCode, onPressed: _applying ? null : () => _apply(l)),
      const SizedBox(height: 12),
    ];
  }

  List<Widget> _notes(L l, Json r) => [
        Text(l.f2InviteRules, style: BC.subtle),
        const SizedBox(height: 4),
        Text(l.f2InviteCap((r['max_rewards'] as num).toInt()), style: BC.subtle),
      ];
}
