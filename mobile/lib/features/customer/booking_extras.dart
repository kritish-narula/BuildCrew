import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/feat2_widgets.dart' show BillButton;
import '../../widgets/schedule.dart';
import 'payment.dart' show ReceiptScreen;

/// Under a finished booking in Bookings -> Past: the receipt, the GST bill (PDF) and the re-fix warranty, one tap each.
class PastBookingActions extends StatefulWidget {
  const PastBookingActions({super.key, required this.state, required this.job, required this.onOpenJob});
  final AppState state;

  /// A row of `customerJobs()`.
  final Json job;

  /// Opens the job page (where the warranty card lives).
  final VoidCallback onOpenJob;
  @override
  State<PastBookingActions> createState() => _PastBookingActionsState();
}

class _PastBookingActionsState extends State<PastBookingActions> {
  bool _busy = false;

  Future<void> _receipt() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final jid = widget.job['id'] as String;
      final all = await widget.state.api.payments();
      final p = all.where((x) => x['job_id'] == jid).firstOrNull;
      if (!mounted) return;
      if (p == null) {
        showError(context, ApiException('err.not_found', ''));
        return;
      }
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ReceiptScreen(
              payment: p,
              workerName: (p['worker_name'] as String?) ?? (widget.job['worker_name'] as String?) ?? '',
              trades: ((p['trades'] as List?) ?? (widget.job['trades'] as List?) ?? const []).cast<String>(),
              warrantyDays: (p['warranty_days'] as num?)?.toInt() ?? 0,
              state: widget.state,
              jobId: jid)));
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final j = widget.job;
    final w = (j['warranty'] as Map?)?.cast<String, dynamic>();
    final days = (w?['days'] as num?)?.toInt() ?? 0;
    final active = w?['active'] == true;
    final until = humanDate(l, w?['until'] as String?);
    final hasPay = const ['held', 'released', 'split'].contains(j['payment_state']);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (hasPay)
        Row(children: [
          Expanded(child: SecondaryButton(key: const ValueKey('pastReceipt'), compact: true, icon: _busy ? Icons.hourglass_top_rounded : Icons.receipt_long_rounded, label: l.receipt, onPressed: _busy ? null : _receipt)),
          const SizedBox(width: 8),
          Expanded(child: BillButton(state: widget.state, jobId: j['id'] as String, label: l.imp1BillShort, compact: true)),
        ]),
      if (days > 0 && until != null) ...[
        if (hasPay) const SizedBox(height: 8),
        InkWell(
          key: const ValueKey('pastWarranty'),
          borderRadius: BorderRadius.circular(12),
          onTap: widget.onOpenJob,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(color: active ? BC.infoSoft : BC.closedSoft, borderRadius: BorderRadius.circular(12)),
            child: Row(children: [
              Icon(Icons.build_circle_rounded, size: 18, color: active ? BC.info : BC.closed),
              const SizedBox(width: 8),
              Expanded(
                child: Text(active ? l.imp1WarrantyUntil(until) : l.imp1WarrantyEnded(until),
                    maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: active ? BC.info : BC.inkSoft)),
              ),
              if (active) const Icon(Icons.chevron_right_rounded, size: 20, color: BC.info),
            ]),
          ),
        ),
      ],
    ]);
  }
}
