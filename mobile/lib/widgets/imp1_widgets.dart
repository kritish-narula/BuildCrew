import 'dart:async';

import 'package:flutter/material.dart';

import '../core/connectivity.dart';
import '../core/theme.dart';
import '../l10n/gen/app_localizations.dart';
import 'common.dart' show StatusPill, timeAgo;

/// App-wide status strip under the status bar: amber "You're offline - actions will be sent when you're back" (with how many
/// are waiting in the Outbox) and a short green "Back online - 2 actions sent". Wrap the whole app (main.dart builder).
/// The screens below keep their own state: only the top padding they see changes while the strip is up.
class ConnectivityBanner extends StatelessWidget {
  const ConnectivityBanner({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: ConnectivityMonitor.instance,
        builder: (ctx, _) {
          final m = ConnectivityMonitor.instance;
          final show = m.offline || m.backOnlineSent != null;
          return Column(children: [
            AnimatedSize(
              duration: const Duration(milliseconds: 180),
              alignment: Alignment.topCenter,
              child: SizedBox(
                width: double.infinity,
                child: show ? _Strip(offline: m.offline, pending: m.pending, sent: m.backOnlineSent ?? 0) : null,
              ),
            ),
            // the strip already covers the status bar: screens must not add that space again
            Expanded(child: MediaQuery.removePadding(context: ctx, removeTop: show, child: child)),
          ]);
        },
      );
}

class _Strip extends StatelessWidget {
  const _Strip({required this.offline, required this.pending, required this.sent});
  final bool offline;
  final int pending, sent;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final fg = offline ? BC.pendingInk : BC.money;
    final text = offline ? l.imp1Offline : (sent > 0 ? l.imp1BackOnlineSent(sent) : l.imp1BackOnline);
    return Material(
      key: ValueKey(offline ? 'offlineBanner' : 'backOnlineBanner'),
      color: offline ? BC.pendingSoft : BC.moneySoft,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Icon(offline ? Icons.cloud_off_rounded : Icons.cloud_done_rounded, size: 18, color: fg),
            const SizedBox(width: 8),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, height: 1.25, color: fg)),
                if (offline && pending > 0)
                  Text(l.imp1OfflinePending(pending), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: fg)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// "Updated just now" / "Updated 2 min ago" under a pull-to-refresh list. Amber when the data is more than 2 minutes old
/// (typically: offline), so a stale list never looks live.
class UpdatedAgo extends StatefulWidget {
  const UpdatedAgo({super.key, required this.at, this.padding = const EdgeInsets.fromLTRB(4, 0, 4, 6)});
  final DateTime? at;
  final EdgeInsetsGeometry padding;
  @override
  State<UpdatedAgo> createState() => _UpdatedAgoState();
}

class _UpdatedAgoState extends State<UpdatedAgo> {
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final at = widget.at;
    if (at == null) return const SizedBox.shrink();
    final l = L.of(context);
    final age = DateTime.now().difference(at);
    final stale = age > const Duration(minutes: 2);
    return Padding(
      key: const ValueKey('updatedAgo'),
      padding: widget.padding,
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        Icon(stale ? Icons.history_rounded : Icons.sync_rounded, size: 14, color: stale ? BC.pendingInk : BC.inkFaint),
        const SizedBox(width: 4),
        Flexible(
          child: Text(age.inSeconds < 60 ? l.imp1UpdatedNow : l.imp1UpdatedAgo(timeAgo(l, at)),
              maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: stale ? BC.pendingInk : BC.inkMuted)),
        ),
      ]),
    );
  }
}

/// Worker side: "Job changed after your quote" with the way out (update the price, or withdraw it).
class JobChangedNote extends StatelessWidget {
  const JobChangedNote({super.key, this.compact = false});

  /// A pill for lists (My Bids); the full banner for the job page.
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    if (compact) {
      return StatusPill(key: const ValueKey('jobChangedPill'), label: l.imp1JobChanged, color: BC.pendingInk, bg: BC.pendingSoft, icon: Icons.edit_note_rounded);
    }
    return Container(
      key: const ValueKey('jobChangedBanner'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: BC.pendingSoft, borderRadius: BorderRadius.circular(BC.r), border: Border.all(color: BC.pending.withValues(alpha: 0.5))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.edit_note_rounded, color: BC.pendingInk),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l.imp1JobChanged, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, color: BC.pendingInk)),
            const SizedBox(height: 2),
            Text(l.imp1JobChangedSub, style: const TextStyle(fontSize: 14, height: 1.35, color: BC.pendingInk)),
          ]),
        ),
      ]),
    );
  }
}
