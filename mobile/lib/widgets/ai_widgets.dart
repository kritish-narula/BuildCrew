import 'package:flutter/material.dart';

import '../core/ai_summary.dart';
import '../core/api.dart';
import '../core/theme.dart';
import '../l10n/gen/app_localizations.dart';
import 'common.dart';
import 'media.dart' show ReadButton;

/// AI job summary widgets. They read the `ai` JSON documented in `core/ai_summary.dart`
/// (`{text, lang, langs, source, edited, details: {quantities, materials_hint, safety, urgency}}`).

/// Detail chips: "1 point · 350 sq ft · 2 days" (+ "Urgent" / "Soon").
class AiChips extends StatelessWidget {
  const AiChips({super.key, required this.details, required this.lang});
  final Map? details;
  final String lang;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final labels = AiSummary.chips(details, lang);
    final urgency = details?['urgency'];
    if (labels.isEmpty && urgency != 'urgent' && urgency != 'soon') return const SizedBox.shrink();
    Widget chip(String t, {Color bg = Colors.white, Color fg = BC.ink, Color border = BC.line, IconData? icon}) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20), border: Border.all(color: border)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (icon != null) ...[Icon(icon, size: 16, color: fg), const SizedBox(width: 4)],
            Flexible(child: Text(t, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: fg))),
          ]),
        );
    return Wrap(spacing: 8, runSpacing: 8, children: [
      if (urgency == 'urgent') chip(l.aiUrgentChip, bg: const Color(0xFFFEE2E2), fg: BC.danger, border: BC.danger, icon: Icons.bolt_rounded),
      if (urgency == 'soon') chip(l.aiSoonChip, bg: BC.pendingSoft, fg: BC.pendingInk, border: BC.pending, icon: Icons.schedule_rounded),
      for (final t in labels) chip(t),
    ]);
  }
}

/// The "Job summary" card. Workers: top of the job, with a speaker button that reads it aloud (AudioFocus stops it on leave) and the
/// "AI summary - check the photos & voice note" caption. Customers ([customerView]): "Workers will see" + [onEdit] ("Edit summary").
class AiSummaryCard extends StatelessWidget {
  const AiSummaryCard({super.key, required this.ai, required this.uiLang, this.onEdit, this.onReset, this.customerView = false, this.index});
  final Json ai;
  final String uiLang;
  final bool customerView;

  /// "Work 2" label for jobs with several works.
  final int? index;
  final VoidCallback? onEdit, onReset;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final text = AiSummary.textFor(ai, uiLang).trim();
    if (text.isEmpty) return const SizedBox.shrink();
    final lang = AiSummary.langFor(ai, uiLang);
    final d = (ai['details'] as Map?)?.cast<String, dynamic>();
    final edited = ai['edited'] == true;
    final materials = ((d?['materials_hint'] as List?) ?? const []).whereType<String>().toList();
    final safety = ((d?['safety'] as List?) ?? const []).whereType<String>().toList();
    final caption = customerView ? (edited ? l.aiEditedByYou : null) : (edited ? l.aiCaptionCustomer : l.aiCaption);
    return AppCard(
      key: const ValueKey('aiSummaryCard'),
      color: BC.brandSoft,
      borderColor: BC.brand,
      padding: const EdgeInsets.fromLTRB(BC.pad, 10, 6, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.auto_awesome_rounded, color: BC.brandDark, size: 22),
          const SizedBox(width: 8),
          Expanded(
            child: Text(index == null ? (customerView ? l.aiWorkersWillSee : l.aiJobSummary) : '${customerView ? l.aiWorkersWillSee : l.aiJobSummary} · ${l.workN(index!)}',
                maxLines: 2, overflow: TextOverflow.ellipsis, style: context.tt.titleMedium!.copyWith(color: BC.brandDark)),
          ),
          if (!customerView) ReadButton(text: text, lang: lang, size: 44),
          if (customerView && onEdit != null)
            TextButton.icon(
              key: const ValueKey('aiEditBtn'),
              onPressed: onEdit,
              icon: const Icon(Icons.edit_rounded, size: 18),
              label: Text(l.aiEdit),
            ),
        ]),
        Padding(
          padding: const EdgeInsets.only(right: 10, top: 2),
          child: Text(text, key: const ValueKey('aiSummaryText'), style: context.tt.titleLarge!.copyWith(height: 1.35, fontWeight: FontWeight.w600)),
        ),
        if (AiSummary.chips(d, lang).isNotEmpty || d?['urgency'] == 'urgent' || d?['urgency'] == 'soon') ...[
          const SizedBox(height: 10),
          Padding(padding: const EdgeInsets.only(right: 10), child: AiChips(details: d, lang: lang)),
        ],
        if (materials.isNotEmpty) ...[
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.inventory_2_outlined, size: 18, color: BC.inkSoft),
              const SizedBox(width: 6),
              Expanded(child: Text(l.aiMaterials(materials.join(', ')), style: BC.subtle)),
            ]),
          ),
        ],
        for (final s in safety)
          Padding(
            padding: const EdgeInsets.only(top: 6, right: 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.warning_amber_rounded, size: 18, color: BC.pendingInk),
              const SizedBox(width: 6),
              Expanded(child: Text(s, style: BC.subtle.copyWith(color: BC.pendingInk))),
            ]),
          ),
        if (caption != null || (customerView && edited && onReset != null)) ...[
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(right: 10),
            child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
              if (caption != null) Text(caption, style: BC.caption),
              if (customerView && edited && onReset != null)
                InkWell(
                  key: const ValueKey('aiResetBtn'),
                  onTap: onReset,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(l.aiUseAiAgain, style: BC.caption.copyWith(color: BC.brandDark, fontWeight: FontWeight.w700, decoration: TextDecoration.underline)),
                  ),
                ),
            ]),
          ),
        ],
      ]),
    );
  }
}

/// Post-a-job review step: the summary the workers will see, made from the written text (+ voice transcript when there is one),
/// with a loading shimmer, an "Edit" field and graceful silence when the server has no summary ([Api.aiSummarize] -> `available: false` or an error).
/// [onOverride] gets the customer's own wording (null = back to the AI's); it is posted as `ai_summary_text`.
class AiReviewCard extends StatefulWidget {
  const AiReviewCard({
    super.key,
    required this.api,
    required this.trade,
    required this.text,
    required this.lang,
    required this.uiLang,
    required this.onOverride,
    this.audioKey,
    this.transcript,
    this.photoKeys = const [],
    this.summaryOverride,
    this.index,
  });
  final Api api;
  final String trade, text, lang, uiLang;
  final String? audioKey, transcript, summaryOverride;
  final List<String> photoKeys;
  final int? index;
  final ValueChanged<String?> onOverride;

  @override
  State<AiReviewCard> createState() => _AiReviewCardState();
}

class _AiReviewCardState extends State<AiReviewCard> {
  Json? _ai;
  bool _loading = true, _editing = false;
  String? _override;
  final _ctl = TextEditingController();
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _override = widget.summaryOverride;
    _load();
  }

  @override
  void didUpdateWidget(AiReviewCard old) {
    super.didUpdateWidget(old);
    if (old.trade != widget.trade || old.text != widget.text || old.audioKey != widget.audioKey || old.lang != widget.lang) _load();
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final seq = ++_seq;
    setState(() => _loading = true);
    try {
      final j = await widget.api.aiSummarize(
          trade: widget.trade, text: widget.text, lang: widget.lang, audioKey: widget.audioKey, transcript: widget.transcript, photoKeys: widget.photoKeys);
      if (!mounted || seq != _seq) return;
      setState(() {
        _ai = j['available'] == false ? null : j;
        _loading = false;
      });
    } catch (_) {
      if (mounted && seq == _seq) {
        setState(() {
          _ai = null;
          _loading = false;
        });
      }
    }
  }

  void _startEdit() {
    final ai = _ai;
    if (ai == null) return;
    _ctl.text = _override ?? AiSummary.textFor(ai, widget.uiLang);
    setState(() => _editing = true);
  }

  void _save() {
    final t = _ctl.text.trim();
    setState(() {
      _override = t.isEmpty ? null : t;
      _editing = false;
    });
    widget.onOverride(_override);
  }

  void _reset() {
    setState(() => _override = null);
    widget.onOverride(null);
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    if (_loading) {
      return Column(key: const ValueKey('aiLoading'), crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(l.aiLoading, style: BC.caption),
        const SizedBox(height: 6),
        const SkeletonList(count: 1, itemHeight: 96, shrink: true, padding: EdgeInsets.zero),
      ]);
    }
    final ai = _ai;
    if (ai == null) return const SizedBox.shrink(); // unavailable: the step simply has no card
    final shown = _override == null
        ? ai
        : {
            ...ai,
            'text': _override,
            'langs': {for (final k in AiSummary.storedLangs) k: _override},
            'lang': widget.lang,
            'source': 'customer',
            'edited': true,
          };
    return Column(key: const ValueKey('aiReview'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_editing)
        AppCard(
          color: BC.brandSoft,
          borderColor: BC.brand,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(l.aiEditSummary, style: context.tt.titleMedium!.copyWith(color: BC.brandDark)),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('aiEditField'),
              controller: _ctl,
              autofocus: true,
              minLines: 2,
              maxLines: 5,
              maxLength: 400,
              textInputAction: TextInputAction.newline,
              style: const TextStyle(fontSize: 18),
              decoration: InputDecoration(hintText: l.aiEditHint, filled: true, fillColor: Colors.white),
            ),
            const SizedBox(height: 4),
            Row(children: [
              Expanded(child: SecondaryButton(label: l.cancel, onPressed: () => setState(() => _editing = false))),
              const SizedBox(width: 12),
              Expanded(child: PrimaryButton(key: const ValueKey('aiSaveBtn'), label: l.save, onPressed: _save)),
            ]),
          ]),
        )
      else
        AiSummaryCard(ai: shown, uiLang: widget.uiLang, customerView: true, index: widget.index, onEdit: _startEdit, onReset: _reset),
      const SizedBox(height: 6),
      Text(l.aiPreviewNote, style: BC.caption),
    ]);
  }
}

/// "Edit summary" dialog (customer job screen). Returns the new text, or null when cancelled.
Future<String?> showAiEditDialog(BuildContext context, String initial) {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (c) {
      final l = L.of(c);
      return AlertDialog(
        title: Text(l.aiEditSummary),
        content: TextField(
          key: const ValueKey('aiEditField'),
          controller: ctl,
          autofocus: true,
          minLines: 2,
          maxLines: 5,
          maxLength: 400,
          style: const TextStyle(fontSize: 18),
          decoration: InputDecoration(hintText: l.aiEditHint),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: Text(l.cancel)),
          FilledButton(key: const ValueKey('aiSaveBtn'), onPressed: () => Navigator.pop(c, ctl.text.trim()), child: Text(l.save)),
        ],
      );
    },
  ); // the controller is left to the GC: disposing it on pop would race the dialog's exit animation
}

/// The summary on a feed card: up to 3 lines + detail chips + a speaker button.
class AiCardSummary extends StatelessWidget {
  const AiCardSummary({super.key, required this.ai, required this.uiLang});
  final Json ai;
  final String uiLang;

  @override
  Widget build(BuildContext context) {
    final text = AiSummary.textFor(ai, uiLang).trim();
    if (text.isEmpty) return const SizedBox.shrink();
    final lang = AiSummary.langFor(ai, uiLang);
    final d = (ai['details'] as Map?)?.cast<String, dynamic>();
    return Container(
      key: const ValueKey('aiCardSummary'),
      padding: const EdgeInsets.fromLTRB(12, 8, 2, 10),
      decoration: BoxDecoration(color: BC.brandSoft, borderRadius: BorderRadius.circular(BC.r)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(text, maxLines: 3, overflow: TextOverflow.ellipsis, style: context.tt.titleSmall!.copyWith(height: 1.35, fontWeight: FontWeight.w600)),
              if (AiSummary.chips(d, lang).isNotEmpty) ...[const SizedBox(height: 8), AiChips(details: d, lang: lang)],
            ]),
          ),
        ),
        ReadButton(text: text, lang: lang, size: 40),
      ]),
    );
  }
}
