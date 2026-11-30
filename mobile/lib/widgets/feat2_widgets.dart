import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/api.dart';
import '../core/app_state.dart';
import '../core/bill_pdf.dart';
import '../core/feat2_logic.dart';
import '../core/theme.dart';
import '../l10n/gen/app_localizations.dart';
import 'common.dart';

/// Friendly text for the errors of availability, referrals and bills (server messages are already localised;
/// demo mode raises bare codes). Everything else falls back to [errorText].
String feat2ErrorText(L l, Object e) {
  if (e is ApiException && e.message.isEmpty) {
    switch (e.code) {
      case 'err.referral_invalid':
        return l.f2ErrReferralInvalid;
      case 'err.referral_self':
        return l.f2ErrReferralSelf;
      case 'err.referral_role':
        return l.f2ErrReferralRole;
      case 'err.referral_already':
        return l.f2ErrReferralAlready;
      case 'err.referral_too_late':
        return l.f2ErrReferralLate;
      case 'err.referral_device':
        return l.f2ErrReferralDevice;
      case 'err.gstin_invalid':
        return l.f2ErrGstin;
      case 'err.bill_not_ready':
        return l.f2ErrBillNotReady;
      case 'err.day_booked':
        return l.f2ErrDayBooked;
    }
  }
  return errorText(l, e);
}

void showFeat2Error(BuildContext context, Object e) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(feat2ErrorText(L.of(context), e), style: const TextStyle(fontSize: 15, height: 1.4, color: Colors.white)), backgroundColor: BC.ink));
}

/// "Free tomorrow" / "Free Sat" (or "Half day ...") from a worker card's `availability` map. Renders nothing when no day soon is free.
class AvailabilityChip extends StatelessWidget {
  const AvailabilityChip({super.key, required this.availability, this.today});
  final Object? availability;
  final DateTime? today;

  /// True when [chipFor] would show something (lets a parent decide about spacing).
  static bool has(Object? availability, [DateTime? today]) =>
      availability is Map && freeChip(availability.cast<String, dynamic>(), today ?? DateTime.now()) != null;

  @override
  Widget build(BuildContext context) {
    if (availability is! Map) return const SizedBox.shrink();
    final c = freeChip((availability as Map).cast<String, dynamic>(), today ?? DateTime.now());
    if (c == null) return const SizedBox.shrink();
    final l = L.of(context);
    final day = DateFormat('EEE').format(c.day);
    final label = c.tomorrow ? (c.half ? l.f2HalfTomorrow : l.f2FreeTomorrow) : (c.half ? l.f2HalfOn(day) : l.f2FreeOn(day));
    return StatusPill(
      key: const ValueKey('freeChip'),
      label: label,
      color: c.half ? BC.pendingInk : BC.money,
      bg: c.half ? BC.pendingSoft : BC.moneySoft,
      icon: Icons.event_available_rounded,
    );
  }
}

/// "Download bill (PDF)": fetches the bill data (same JSON in live and demo mode), checks that it adds up, draws the PDF on the
/// phone and opens the share sheet. [assignmentId] = one team worker's settlement bill.
class BillButton extends StatefulWidget {
  const BillButton({super.key, required this.state, required this.jobId, this.assignmentId, this.label, this.compact = false});
  final AppState state;
  final String jobId;
  final String? assignmentId;
  final String? label;
  final bool compact;
  @override
  State<BillButton> createState() => _BillButtonState();
}

class _BillButtonState extends State<BillButton> {
  bool _busy = false;

  Future<void> _go() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bill = await widget.state.api.jobBill(widget.jobId, assignmentId: widget.assignmentId);
      assert(billProblems(bill).isEmpty, 'bill does not add up: ${billProblems(bill)}');
      await shareBillPdf(bill);
    } catch (e) {
      if (mounted) showFeat2Error(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return SecondaryButton(
      key: const ValueKey('downloadBill'),
      compact: widget.compact,
      icon: _busy ? Icons.hourglass_top_rounded : Icons.picture_as_pdf_rounded,
      label: _busy ? l.f2BillPreparing : (widget.label ?? l.f2DownloadBill),
      onPressed: _busy ? null : _go,
    );
  }
}
