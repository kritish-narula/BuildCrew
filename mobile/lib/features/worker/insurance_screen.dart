import 'package:flutter/material.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/money.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/money_widgets.dart';

/// Worker Profile -> "Insurance": accident cover on days checked in through BuildCrew, how to claim, the PMSBY tip,
/// and the optional GSTIN (a GST-registered worker gets no "Govt GST on work" added by BuildCrew).
class WorkerInsuranceScreen extends StatefulWidget {
  const WorkerInsuranceScreen({super.key, required this.state, this.initial});
  final AppState state;

  /// Screenshot tests / previews: the profile JSON (`insurance`, `gstin`) without loading.
  final Json? initial;
  @override
  State<WorkerInsuranceScreen> createState() => _WorkerInsuranceScreenState();
}

class _WorkerInsuranceScreenState extends State<WorkerInsuranceScreen> {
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
    final ins = (p?['insurance'] as Map?)?.cast<String, dynamic>() ??
        <String, dynamic>{'enabled': MoneyRules.insuranceEnabled, 'partner_live': MoneyRules.insurancePartnerLive,
          'cover_inr': MoneyRules.insuranceCoverInr, 'support_phone': '+917973493558', 'pmsby_premium_inr': MoneyRules.pmsbyPremiumInr, 'insured_days': 0};
    return Scaffold(
      appBar: AppBar(title: Text(l.mInsuranceTitle)),
      body: p == null
          ? const SkeletonList(count: 2)
          : RefreshIndicator(
              color: BC.brand,
              onRefresh: _load,
              child: ListView(physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
                InsuranceSection(insurance: ins),
                const SizedBox(height: 16),
                WorkerGstinCard(state: widget.state, initial: p['gstin'] as String?),
              ]),
            ),
    );
  }
}
