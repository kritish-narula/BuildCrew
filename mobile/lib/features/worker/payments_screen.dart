import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/pay3_widgets.dart';

/// Worker Profile -> "UPI ID for payments" (payment v3): the UPI ID customers pay the balance to (and where BuildCrew
/// sends the advance and the monthly visit bonus), plus this month's visit bonus line.
class WorkerPaymentsScreen extends StatefulWidget {
  const WorkerPaymentsScreen({super.key, required this.state, this.initial});
  final AppState state;

  /// Screenshot tests / previews: the worker profile JSON (`upi_id`, `visit_bonus`) without loading.
  final Json? initial;
  @override
  State<WorkerPaymentsScreen> createState() => _WorkerPaymentsScreenState();
}

class _WorkerPaymentsScreenState extends State<WorkerPaymentsScreen> {
  Json? _p;

  @override
  void initState() {
    super.initState();
    _p = widget.initial;
    if (_p == null) _load();
  }

  Future<void> _load() async {
    try {
      final p = await widget.state.api.workerProfile();
      if (mounted) setState(() => _p = p);
    } catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final p = _p;
    final vb = (p?['visit_bonus'] as Map?)?.cast<String, dynamic>();
    return Scaffold(
      appBar: AppBar(title: Text(l.p3UpiCardTitle)),
      body: p == null
          ? const SkeletonList(count: 2)
          : RefreshIndicator(
              color: BC.brand,
              onRefresh: _load,
              child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
                WorkerUpiCard(key: ValueKey('upi-${p['upi_id']}'), state: widget.state, initial: p['upi_id'] as String?, onSaved: _load),
                if (vb != null) ...[
                  const SizedBox(height: 16),
                  AppCard(child: VisitBonusCard(bonus: vb, compact: true)),
                ],
              ]),
            ),
    );
  }
}
