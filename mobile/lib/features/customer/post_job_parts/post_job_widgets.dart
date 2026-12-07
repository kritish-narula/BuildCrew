import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme.dart';
import '../../../l10n/gen/app_localizations.dart';
import '../../../widgets/common.dart';
import '../../../widgets/media.dart';
import '../../../widgets/photo_pick.dart';
import '../post_job.dart' show WorkDraft, minPhotos, minDescription;

/// One selectable job under a trade: full-width row, trade colour when picked.
class JobOption extends StatelessWidget {
  const JobOption({super.key, required this.icon, required this.label, required this.color, required this.on, required this.onTap});
  final IconData icon;
  final String label;
  final Color color;
  final bool on;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
        color: on ? color.withValues(alpha: 0.12) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(BC.r), side: BorderSide(color: on ? color : BC.line, width: on ? 2 : 1.2)),
        child: InkWell(
          borderRadius: BorderRadius.circular(BC.r),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(children: [
              IconBadge(icon, color: color, size: 36),
              const SizedBox(width: 10),
              Expanded(child: Text(label, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, height: 1.25))),
              const SizedBox(width: 8),
              Icon(on ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded, color: on ? color : BC.inkFaint, size: 24),
            ]),
          ),
        ),
      );
}

/// − N + control used for headcount and days.
class CountStepper extends StatelessWidget {
  const CountStepper({required this.label, required this.value, required this.min, required this.max, required this.onChanged});
  final String label;
  final int value, min, max;
  final ValueChanged<int> onChanged;

  Future<void> _type(BuildContext context) async {
    final l = L.of(context);
    final c = TextEditingController(text: value == 0 ? '' : '$value');
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(label),
        content: TextField(
          controller: c,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
          decoration: InputDecoration(helperText: '$min–$max'),
          onSubmitted: (t) => Navigator.pop(ctx, int.tryParse(t)),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(l.cancel)),
          FilledButton(onPressed: () => Navigator.pop(ctx, int.tryParse(c.text)), child: Text(l.ok)),
        ],
      ),
    );
    if (v != null) onChanged(v.clamp(min, max));
  }
  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
        IconButton.filledTonal(tooltip: L.of(context).uixDecrease(label), onPressed: value > min ? () => onChanged(value - 1) : null, icon: const Icon(Icons.remove_rounded)),
        // tap the number to type it (25 workers without 25 taps)
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _type(context),
          child: SizedBox(
            width: 52,
            height: 44,
            child: Center(child: Text('$value', textAlign: TextAlign.center, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, fontFeatures: BC.tabular, decoration: TextDecoration.underline, decorationStyle: TextDecorationStyle.dotted))),
          ),
        ),
        IconButton.filledTonal(tooltip: L.of(context).uixIncrease(label), onPressed: value < max ? () => onChanged(value + 1) : null, icon: const Icon(Icons.add_rounded)),
      ]);
}

class WorkCardEditor extends StatelessWidget {
  const WorkCardEditor({required this.index, required this.draft, required this.onChanged, required this.onRecord, required this.onRetryUpload, this.onRemove});
  final int index;
  final WorkDraft draft;
  final VoidCallback onChanged, onRecord, onRetryUpload;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final s = TradeStyle.of(draft.trade);
    final a = draft.audio;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(color: BC.ink, borderRadius: BorderRadius.circular(8)),
              child: Text(l.workN(index + 1), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(width: 8),
            Icon(s.icon, color: s.color),
            const SizedBox(width: 4),
            Text(tradeLabel(l, draft.trade), style: TextStyle(color: s.color, fontWeight: FontWeight.w700, fontSize: 17)),
            const Spacer(),
            // Speaker chip: which work has which audio, at a glance.
            if (a != null) StatusPill(label: '🔊 ${mmss(a.seconds)}', color: BC.brandDark, bg: BC.brandSoft),
            if (onRemove != null) IconButton(tooltip: l.uixRemoveWork, onPressed: onRemove, icon: const Icon(Icons.close_rounded)),
          ]),
          const SizedBox(height: 12),
          // Photos 1–5
          SizedBox(
            height: 84,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (final (i, p) in draft.photos.indexed)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Stack(children: [
                    ClipRRect(borderRadius: BorderRadius.circular(12), child: AppImage(p, width: 84, height: 84)),
                    Positioned(
                      top: 2,
                      right: 2,
                      child: GestureDetector(
                        onTap: () {
                          draft.photos.removeAt(i);
                          onChanged();
                        },
                        child: const CircleAvatar(radius: 13, backgroundColor: Colors.black54, child: Icon(Icons.close, size: 16, color: Colors.white)),
                      ),
                    ),
                  ]),
                ),
              if (draft.photos.length < 5)
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () async {
                    // several photos from the gallery in one go (max 5 per work)
                    final ps = await pickPhotos(context, remaining: 5 - draft.photos.length);
                    if (ps.isNotEmpty) {
                      draft.photos.addAll(ps);
                      onChanged();
                    }
                  },
                  child: Container(
                    width: 84,
                    height: 84,
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: BC.line, width: 2)),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      const Icon(Icons.add_a_photo_rounded, color: BC.inkSoft),
                      Text('${draft.photos.length}/5', style: const TextStyle(color: BC.inkSoft, fontWeight: FontWeight.w700)),
                    ]),
                  ),
                ),
            ]),
          ),
          const SizedBox(height: 6),
          Row(children: [
            Icon(draft.photos.length >= minPhotos ? Icons.check_circle_rounded : Icons.photo_camera_outlined, size: 16,
                color: draft.photos.length >= minPhotos ? BC.money : BC.pendingInk),
            const SizedBox(width: 6),
            Expanded(
              child: Text(l.pjPhotosCount(draft.photos.length, minPhotos), maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: draft.photos.length >= minPhotos ? BC.money : BC.pendingInk)),
            ),
          ]),
          const SizedBox(height: 10),
          TextField(
            controller: draft.text,
            minLines: 3,
            maxLines: 5,
            maxLength: 300,
            style: const TextStyle(fontSize: 16),
            decoration: InputDecoration(hintText: l.pjDescHint, counterText: ''),
            onChanged: (_) => onChanged(),
          ),
          const SizedBox(height: 4),
          // Live counter "32/50" + why we ask.
          Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            InfoTip(text: l.pjDescHelper),
            const Spacer(),
            Text('${draft.descLength}/$minDescription',
                style: TextStyle(fontWeight: FontWeight.w700, fontFeatures: BC.tabular, color: draft.descLength >= minDescription ? BC.money : BC.danger)),
          ]),
          const SizedBox(height: 12),
          // AUDIO DESCRIPTION — the prominent action.
          if (a == null) ...[
            // The voice note is required (most workers can't read): ask for Hindi and detail.
            Container(
              key: const ValueKey('voiceHint'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: BC.brandSoft, borderRadius: BorderRadius.circular(12)),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.record_voice_over_rounded, size: 20, color: BC.brandDark),
                const SizedBox(width: 8),
                Expanded(child: Text(l.pjVoiceHint, style: const TextStyle(fontSize: 13.5, height: 1.35, color: BC.ink))),
              ]),
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              onPressed: onRecord,
              style: FilledButton.styleFrom(backgroundColor: BC.ink),
              icon: const Icon(Icons.mic_rounded, size: 28),
              label: BtnLabel(l.recordVoiceNote),
            ),
          ] else ...[
            AudioPlayerCard(url: a.path, durationSec: a.seconds, sizeKb: a.bytes ~/ 1024, label: l.voiceNoteRecorded(mmss(a.seconds))),
            const SizedBox(height: 6),
            Row(children: [
              if (draft.uploading)
                StatusPill(label: l.uploading, color: BC.info, bg: BC.infoSoft, icon: Icons.cloud_upload_outlined)
              else if (draft.uploadFailed)
                InkWell(
                  onTap: onRetryUpload,
                  child: StatusPill(label: l.waitingToUpload, color: const Color(0xFF92400E), bg: BC.pendingSoft, icon: Icons.cloud_off_rounded),
                )
              else
                StatusPill(label: l.uploaded, color: BC.money, bg: BC.moneySoft, icon: Icons.cloud_done_rounded),
              const Spacer(),
              TextButton.icon(onPressed: onRecord, icon: const Icon(Icons.replay_rounded), label: BtnLabel(l.recordAgain)),
            ]),
          ],
        ]),
      ),
    );
  }
}
