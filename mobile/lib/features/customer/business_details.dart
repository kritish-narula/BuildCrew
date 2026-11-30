import 'package:flutter/material.dart';

import '../../core/app_state.dart';
import '../../core/feat2_logic.dart';
import '../../core/theme.dart';
import '../../l10n/gen/app_localizations.dart';
import '../../widgets/common.dart';
import '../../widgets/feat2_widgets.dart';

/// Profile -> "Business details": GSTIN + billing address (+ business name for contractors). Printed on GST bills.
class BusinessDetailsScreen extends StatefulWidget {
  const BusinessDetailsScreen({super.key, required this.state});
  final AppState state;
  @override
  State<BusinessDetailsScreen> createState() => _BusinessDetailsScreenState();
}

class _BusinessDetailsScreenState extends State<BusinessDetailsScreen> {
  final _name = TextEditingController(), _gstin = TextEditingController(), _addr = TextEditingController();
  bool _loaded = false, _saving = false;
  String? _gstinError;

  bool get _contractor => widget.state.user?.isContractor ?? false;

  @override
  void initState() {
    super.initState();
    widget.state.api.billingDetails().then((r) {
      if (!mounted) return;
      setState(() {
        _name.text = (r['business_name'] as String?) ?? '';
        _gstin.text = (r['gstin'] as String?) ?? '';
        _addr.text = (r['billing_address'] as String?) ?? '';
        _loaded = true;
      });
    }).catchError((Object e) {
      if (mounted) {
        setState(() => _loaded = true);
        showFeat2Error(context, e);
      }
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _gstin.dispose();
    _addr.dispose();
    super.dispose();
  }

  Future<void> _save(L l) async {
    final g = normalizeGstin(_gstin.text);
    if (g.isNotEmpty && !validGstin(g)) {
      setState(() => _gstinError = l.f2ErrGstin);
      return;
    }
    setState(() {
      _gstinError = null;
      _saving = true;
    });
    try {
      final r = await widget.state.api.setBillingDetails(businessName: _contractor ? _name.text : null, gstin: g, billingAddress: _addr.text);
      if (_contractor) await widget.state.updateUser(orgName: (r['business_name'] as String?) ?? '');
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(l.f2DetailsSaved)));
      Navigator.of(context).maybePop();
    } catch (e) {
      if (mounted) showFeat2Error(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l.f2BusinessDetails)),
      body: !_loaded
          ? const SkeletonList(count: 3, itemHeight: 80)
          : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
              Text(l.f2BusinessDetailsSub, style: context.tt.bodyLarge),
              const SizedBox(height: 16),
              if (_contractor) ...[
                TextField(key: const ValueKey('bizName'), controller: _name, textCapitalization: TextCapitalization.words, decoration: InputDecoration(labelText: l.f2BusinessName)),
                const SizedBox(height: 14),
              ],
              TextField(
                key: const ValueKey('gstin'),
                controller: _gstin,
                textCapitalization: TextCapitalization.characters,
                maxLength: 15,
                decoration: InputDecoration(labelText: l.f2Gstin, hintText: l.f2GstinHint, errorText: _gstinError, counterText: ''),
              ),
              const SizedBox(height: 4),
              Text(l.f2GstinNote, style: BC.caption),
              const SizedBox(height: 14),
              TextField(key: const ValueKey('billAddr'), controller: _addr, minLines: 2, maxLines: 4, textCapitalization: TextCapitalization.sentences, decoration: InputDecoration(labelText: l.f2BillingAddress)),
              const SizedBox(height: 20),
              PrimaryButton(label: l.f2SaveDetails, onPressed: _saving ? null : () => _save(l)),
            ]),
    );
  }
}
