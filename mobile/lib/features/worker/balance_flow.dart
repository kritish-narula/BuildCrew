import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/media.dart' show StarInput;
import '../../widgets/wk5_widgets.dart';

/// "Paisa mila" from the worker home or the job screen (wk5):
///   confirm the balance -> rate the customer (skipped when already rated) -> "+₹16 bonus added, on 1 Jan" celebration.
/// "Nahi mila" keeps the payment v3 dispute path (confirm dialog -> balance_unpaid dispute) and never asks for a rating.

/// Returns true when the server took the "Paisa mila". [a] = the worker's assignment row (`ratings`, `balance`).
Future<bool> runPaisaMila(BuildContext context, AppState state, Json a) async {
  final aid = '${a['id']}';
  HapticFeedback.mediumImpact();
  Json res;
  try {
    res = await state.api.confirmBalance(aid, true);
  } catch (e) {
    if (context.mounted) showError(context, e);
    return false;
  }
  if (!context.mounted) return true;
  final rated = (a['ratings'] as Map?)?['worker_to_customer'] != null;
  if (!rated) {
    final bal = (a['balance'] as Map?) ?? const {};
    final name = ((bal['customer_name'] as String?) ?? (a['customer_name'] as String?) ?? '').trim().split(' ').first;
    await showRateCustomerSheet(context, state, aid, name);
    if (!context.mounted) return true;
  }
  await showBonusSuccessSheet(context, res);
  return true;
}

/// "Nahi mila": asks once more, then reports it (the advance stays held, support steps in). True when sent.
Future<bool> runNahiMila(BuildContext context, AppState state, String assignmentId) async {
  final l = L.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(l.p3NahiTitle),
      content: Text(l.p3NahiBody, style: const TextStyle(fontSize: 16, height: 1.4)),
      actions: [
        TextButton(key: const ValueKey('nahiCancel'), onPressed: () => Navigator.pop(c, false), child: Text(l.cancel)),
        FilledButton(
            key: const ValueKey('nahiConfirm'),
            onPressed: () => Navigator.pop(c, true),
            style: FilledButton.styleFrom(backgroundColor: BC.danger),
            child: Text(l.mNahiMila)),
      ],
    ),
  );
  if (ok != true || !context.mounted) return false;
  try {
    await state.api.confirmBalance(assignmentId, false);
  } catch (e) {
    if (context.mounted) showError(context, e);
    return false;
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        backgroundColor: BC.ink, content: Text(l.mNahiMilaSent, style: const TextStyle(fontSize: 15, height: 1.4, color: Colors.white))));
  }
  return true;
}

/// Stars (clear about the work, paid on time) + optional quick tags. True when a rating was sent, false on Skip.
Future<bool> showRateCustomerSheet(BuildContext context, AppState state, String assignmentId, String name) async {
  final r = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => _RateCustomerSheet(state: state, assignmentId: assignmentId, name: name),
  );
  return r == true;
}

class _RateCustomerSheet extends StatefulWidget {
  const _RateCustomerSheet({required this.state, required this.assignmentId, required this.name});
  final AppState state;
  final String assignmentId, name;
  @override
  State<_RateCustomerSheet> createState() => _RateCustomerSheetState();
}

class _RateCustomerSheetState extends State<_RateCustomerSheet> {
  int _clarity = 0, _paid = 0;
  final _tags = <String>{};
  bool _busy = false;

  Future<void> _send() async {
    final l = L.of(context);
    final labels = {'paid': l.wk5TagPaidOnTime, 'clear': l.wk5TagClearWork, 'polite': l.wk5TagPolite};
    setState(() => _busy = true);
    try {
      final comment = _tags.isEmpty ? null : [for (final t in _tags) labels[t]].join(', ');
      await widget.state.api.rateCustomer(widget.assignmentId, _clarity, _paid, comment);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final tags = [('paid', l.wk5TagPaidOnTime, Icons.payments_rounded), ('clear', l.wk5TagClearWork, Icons.record_voice_over_rounded),
      ('polite', l.wk5TagPolite, Icons.sentiment_satisfied_alt_rounded)];
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(key: const ValueKey('rateCustomerSheet'), mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(widget.name.isEmpty ? l.rateCustomerTitle : l.wk5RateTitle(widget.name), style: context.tt.titleLarge!.copyWith(fontWeight: FontWeight.w800)),
          const SizedBox(height: 2),
          Text(l.wk5RateSub, style: BC.subtle),
          const SizedBox(height: 14),
          Text(l.rateClarity, style: context.tt.titleSmall),
          FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: StarInput(key: const ValueKey('rateSheetClarity'), value: _clarity, size: 48, onChanged: (v) => setState(() => _clarity = v))),
          const SizedBox(height: 8),
          Text(l.rateTimelyPayment, style: context.tt.titleSmall),
          FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: StarInput(key: const ValueKey('rateSheetPaid'), value: _paid, size: 48, onChanged: (v) => setState(() => _paid = v))),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final (id, label, icon) in tags)
              FilterChip(
                key: ValueKey('rateTag-$id'),
                avatar: Icon(icon, size: 18),
                label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
                selected: _tags.contains(id),
                materialTapTargetSize: MaterialTapTargetSize.padded,
                onSelected: (on) => setState(() => on ? _tags.add(id) : _tags.remove(id)),
              ),
          ]),
          const SizedBox(height: 16),
          PrimaryButton(
            key: const ValueKey('rateSheetSend'),
            color: BC.money,
            icon: Icons.send_rounded,
            label: l.wk5RateSend,
            busy: _busy,
            onPressed: _clarity == 0 || _paid == 0 ? null : _send,
          ),
          const SizedBox(height: 4),
          TextButton(
            key: const ValueKey('rateSheetSkip'),
            style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            onPressed: _busy ? null : () => Navigator.pop(context, false),
            child: Text(l.wk5RateSkip),
          ),
        ]),
      ),
    );
  }
}

/// The celebration sheet after "Paisa mila" (+ rating).
Future<void> showBonusSuccessSheet(BuildContext context, Json balance) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: SingleChildScrollView(child: BonusSuccessView(balance: balance, onDone: () => Navigator.pop(c))),
      ),
    );
