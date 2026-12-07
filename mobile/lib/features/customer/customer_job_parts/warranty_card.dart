import 'package:flutter/material.dart';

import '../../../core/api.dart';
import '../../../core/app_state.dart';
import '../../../core/theme.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../widgets/common.dart';
import '../../../widgets/schedule.dart';
import '../../../widgets/trust_widgets.dart';
import '../../common/completion_ui.dart';
import '../customer_home.dart' show customerRoute;
import '../customer_job.dart' show CustomerJobScreen;

/// After release: "Guaranteed until ..." with "Problem came back" (free re-fix by the same worker), or why it is not possible.
class WarrantyCard extends StatefulWidget {
  const WarrantyCard({required this.state, required this.job, required this.a, required this.warranty, required this.workerName, required this.reload});
  final AppState state;
  final Json job, a, warranty;
  final String workerName;
  final Future<void> Function({bool silent}) reload;
  @override
  State<WarrantyCard> createState() => _WarrantyCardState();
}

class _WarrantyCardState extends State<WarrantyCard> {
  bool _busy = false;

  String _date(String iso) => humanDate(L.of(context), iso) ?? '';

  Future<void> _report() async {
    final l = L.of(context);
    final r = await showModalBottomSheet<(String, List<String>)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _WarrantySheet(workerName: widget.workerName),
    );
    if (r == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final keys = await uploadPhotos(widget.state.api, r.$2);
      final out = await widget.state.api.requestRefix(widget.job['id'] as String, reason: r.$1, photos: keys);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          backgroundColor: BC.money, content: Text(l.warrantyRequested(widget.workerName), style: const TextStyle(fontSize: 15, height: 1.4, color: Colors.white))));
      await widget.reload();
      if (mounted) {
        await Navigator.of(context).push(customerRoute<void>(builder: (_) => CustomerJobScreen(state: widget.state, jobId: out['job_id'] as String)));
        await widget.reload();
      }
    } catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final w = widget.warranty;
    final until = w['until'] as String?;
    final reason = w['reason'] as String?;
    final Widget body;
    if (w['can_request'] == true && until != null) {
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(l.warrantyUntil(_date(until)), style: BC.subtle),
        const SizedBox(height: 12),
        PrimaryButton(icon: Icons.build_circle_rounded, label: l.warrantyProblem, busy: _busy, color: BC.info, onPressed: _report),
      ]);
    } else if (reason == 'open') {
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(l.warrantyOpen, style: BC.subtle),
        if (w['open_job_id'] != null) ...[
          const SizedBox(height: 10),
          SecondaryButton(
            icon: Icons.visibility_rounded,
            label: l.warrantyOpenView,
            onPressed: () => Navigator.of(context).push(customerRoute<void>(builder: (_) => CustomerJobScreen(state: widget.state, jobId: w['open_job_id'] as String))),
          ),
        ],
      ]);
    } else if (reason == 'limit') {
      body = Text(l.warrantyLimit((w['refixes_used'] as num).toInt(), (w['refixes_max'] as num).toInt()), style: BC.subtle);
    } else {
      body = Text(until == null ? l.warrantyChip((w['days'] as num).toInt()) : l.warrantyExpired(_date(until)), style: BC.subtle);
    }
    return AppCard(
      color: BC.infoSoft,
      borderColor: BC.info.withValues(alpha: 0.35),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const IconBadge(Icons.build_circle_rounded, color: BC.info, size: 40, solid: true),
          const SizedBox(width: 12),
          Expanded(child: Text(l.warrantyTitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: context.tt.titleLarge)),
          WarrantyChip((w['days'] as num).toInt()),
        ]),
        const SizedBox(height: 10),
        body,
      ]),
    );
  }
}

/// "Problem came back": what happened + at least one photo.
class _WarrantySheet extends StatefulWidget {
  const _WarrantySheet({required this.workerName});
  final String workerName;
  @override
  State<_WarrantySheet> createState() => _WarrantySheetState();
}

class _WarrantySheetState extends State<_WarrantySheet> {
  final _reason = TextEditingController();
  List<String> _photos = [];

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final ok = _reason.text.trim().length >= 5 && _photos.isNotEmpty;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(l.warrantySheetTitle, style: context.tt.titleLarge),
            const SizedBox(height: 6),
            Text(l.warrantySheetSub(widget.workerName), style: BC.subtle),
            const SizedBox(height: 14),
            TextField(controller: _reason, maxLines: 3, maxLength: 500, decoration: InputDecoration(hintText: l.warrantyReasonHint), onChanged: (_) => setState(() {})),
            const SizedBox(height: 4),
            Text(l.warrantyPhotosHint, style: BC.caption),
            const SizedBox(height: 8),
            PhotoPickerRow(photos: _photos, onChanged: (p) => setState(() => _photos = p)),
            const SizedBox(height: 16),
            PrimaryButton(
              icon: Icons.build_circle_rounded,
              color: BC.info,
              label: l.warrantySend,
              onPressed: ok ? () => Navigator.pop(context, (_reason.text.trim(), _photos)) : null,
            ),
          ]),
        ),
      ),
    );
  }
}
