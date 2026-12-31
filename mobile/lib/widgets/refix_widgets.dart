import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/theme.dart';
import '../l10n/gen/app_localizations.dart';
import 'common.dart';
import 'media.dart' show ReadButton, bigText;
import 'schedule.dart';

/// Scheduled warranty re-fix (backend domain/refix.py, demo_refix.dart): the worker chooses a time, the customer confirms,
/// the journey opens 2 h before the slot. These widgets are shared by the customer job screen, the worker home and the
/// worker's assignment screen.

/// "Tomorrow, Morning 8–11" / "Fri 2 Jan, 2:30 PM" for the proposed / agreed time ('' when there is none).
String refixWhen(L l, Map? rf) => rf == null ? '' : (scheduleText(l, rf['slot_start'] as String?, rf['slot'] as String?) ?? '');

/// The customer's wish when he asked for another time: "Fri 2 Jan, Evening 4–7" / "Evening 4–7" / "Fri 2 Jan" ('' = none).
String refixPrefText(L l, Map? pref) {
  if (pref == null) return '';
  final day = DateTime.tryParse('${pref['date'] ?? ''}');
  final slot = pref['slot'] as String?;
  final parts = [if (day != null) dayText(l, day), if (slot != null && slotHours.containsKey(slot)) slotLabel(l, slot)];
  return parts.join(', ');
}

String refixReasonLabel(L l, String? r) => switch (r) {
      'busy' => l.rfReasonBusy,
      'unwell' => l.rfReasonUnwell,
      'too_far' => l.rfReasonTooFar,
      _ => l.rfReasonOther,
    };

const refixDeclineReasons = ['busy', 'unwell', 'too_far', 'other'];

String _isoDay(DateTime t) => '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

/// Days a re-fix visit can be put on: today .. the window end (request + 3 days), never a day with no time left
/// (today after 7 PM: no slot, and the exact times end at 9 PM).
List<DateTime> refixDays(DateTime now, String? windowUntil) {
  final today = DateTime(now.year, now.month, now.day);
  final end = DateTime.tryParse(windowUntil ?? '');
  final last = end == null ? today.add(const Duration(days: 3)) : DateTime(end.year, end.month, end.day);
  final out = <DateTime>[];
  for (var d = today; !d.isAfter(last) && out.length < 7; d = d.add(const Duration(days: 1))) {
    if (openSlots(d, now).isNotEmpty || exactTimes(d, now).isNotEmpty) out.add(d);
  }
  return out;
}

/// What the worker picked: day (yyyy-MM-dd), slot (morning | afternoon | evening | exact) and, for exact, "14:30".
typedef RefixPick = ({String day, String slot, String? time});

/// Worker: "When can you come?" - day chips inside the re-fix window, then the shared slot chips (past slots of today
/// hidden) or an exact time. Returns null when closed.
Future<RefixPick?> showRefixTimeSheet(BuildContext context, {required Map refix, required String customerName}) =>
    showModalBottomSheet<RefixPick>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => RefixTimeSheet(refix: refix, customerName: customerName),
    );

class RefixTimeSheet extends StatefulWidget {
  const RefixTimeSheet({super.key, required this.refix, required this.customerName, this.now});
  final Map refix;
  final String customerName;

  /// Tests only: the clock used for the day list.
  final DateTime? now;
  @override
  State<RefixTimeSheet> createState() => _RefixTimeSheetState();
}

class _RefixTimeSheetState extends State<RefixTimeSheet> {
  late final List<DateTime> _days = refixDays(widget.now ?? DateTime.now(), widget.refix['window_until'] as String?);
  DateTime? _day;
  String? _slot;
  TimeOfDay? _time;

  @override
  void initState() {
    super.initState();
    // start on the customer's wish when he gave one and it is still possible, else the first possible day
    final pref = widget.refix['pref'] as Map?;
    final pd = DateTime.tryParse('${pref?['date'] ?? ''}');
    _day = _days.where((d) => pd != null && d.year == pd.year && d.month == pd.month && d.day == pd.day).firstOrNull ?? _days.firstOrNull;
    final ps = pref?['slot'] as String?;
    if (_day != null && ps != null && openSlots(_day!, widget.now ?? DateTime.now()).contains(ps)) _slot = ps;
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final until = DateTime.tryParse('${widget.refix['window_until'] ?? ''}');
    final pref = refixPrefText(l, widget.refix['pref'] as Map?);
    final ok = _day != null && _slot != null && (_slot != 'exact' || _time != null);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(l.rfSheetTitle, style: context.tt.titleLarge),
          const SizedBox(height: 4),
          Text(l.rfSheetSub(widget.customerName), style: BC.subtle),
          if (pref.isNotEmpty) ...[
            const SizedBox(height: 10),
            InfoBanner(icon: Icons.person_pin_circle_rounded, color: BC.info, text: l.rfSheetPref(widget.customerName, pref)),
          ],
          const SizedBox(height: 16),
          Text(l.rfSheetDay, style: context.tt.titleMedium),
          const SizedBox(height: 8),
          if (_days.isEmpty)
            Text(l.schedNoSlotsToday, style: const TextStyle(color: BC.pendingInk, fontSize: 15))
          else
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final d in _days)
                ChoiceChip(
                  key: ValueKey('rfDay-${_isoDay(d)}'),
                  selected: _day == d,
                  label: Text(dayText(l, d), style: const TextStyle(fontSize: 16)),
                  onSelected: (_) => setState(() {
                    _day = d;
                    if (_slot != null && _slot != 'exact' && !openSlots(d, DateTime.now()).contains(_slot)) _slot = null;
                    if (_slot == 'exact') _time = null;
                  }),
                ),
            ]),
          if (until != null) ...[
            const SizedBox(height: 6),
            Text(l.rfSheetWindow(dayText(l, until)), style: BC.caption),
          ],
          if (_day != null) ...[
            const SizedBox(height: 16),
            Text(l.rfSheetTime, style: context.tt.titleMedium),
            const SizedBox(height: 8),
            TimeChoice(
              key: ValueKey('rfTime-${_isoDay(_day!)}'),
              day: _day!,
              slot: _slot,
              time: _time,
              onSlot: (s) => setState(() {
                _slot = s;
                _time = null;
              }),
              onExact: (t) => setState(() {
                _slot = 'exact';
                _time = t;
              }),
            ),
          ],
          const SizedBox(height: 20),
          PrimaryButton(
            key: const ValueKey('rfSendTime'),
            big: true,
            icon: Icons.send_rounded,
            label: l.rfSheetSend,
            onPressed: ok
                ? () => Navigator.of(context).pop<RefixPick>((
                      day: _isoDay(_day!),
                      slot: _slot!,
                      time: _slot == 'exact' && _time != null ? '${_time!.hour.toString().padLeft(2, '0')}:${_time!.minute.toString().padLeft(2, '0')}' : null,
                    ))
                : null,
          ),
        ]),
      ),
    );
  }
}

/// Worker: "Why can't you do it?" - reason chips (busy / unwell / too far / other) and an optional note. -> (reason, note).
Future<(String, String?)?> showRefixDeclineSheet(BuildContext context) => showModalBottomSheet<(String, String?)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => const RefixDeclineSheet(),
    );

class RefixDeclineSheet extends StatefulWidget {
  const RefixDeclineSheet({super.key});
  @override
  State<RefixDeclineSheet> createState() => _RefixDeclineSheetState();
}

class _RefixDeclineSheetState extends State<RefixDeclineSheet> {
  String? _reason;
  final _note = TextEditingController();

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(l.rfDeclineTitle, style: context.tt.titleLarge),
            const SizedBox(height: 4),
            Text(l.rfDeclineSub, style: BC.subtle),
            const SizedBox(height: 14),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final r in refixDeclineReasons)
                ChoiceChip(
                  key: ValueKey('rfReason-$r'),
                  selected: _reason == r,
                  label: Text(refixReasonLabel(l, r), style: const TextStyle(fontSize: 16)),
                  onSelected: (_) => setState(() => _reason = r),
                ),
            ]),
            const SizedBox(height: 12),
            TextField(controller: _note, maxLines: 2, maxLength: 300, decoration: InputDecoration(hintText: l.rfDeclineNote)),
            const SizedBox(height: 8),
            PrimaryButton(
              key: const ValueKey('rfDeclineSend'),
              color: BC.danger,
              icon: Icons.send_rounded,
              label: l.rfDeclineSend,
              onPressed: _reason == null ? null : () => Navigator.of(context).pop((_reason!, _note.text.trim().isEmpty ? null : _note.text.trim())),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Customer: "Ask for another time" with an optional preferred day and slot. -> (day | null, slot | null); null = closed.
Future<(String?, String?)?> showRefixAnotherTimeSheet(BuildContext context, {required Map refix, required String workerName}) =>
    showModalBottomSheet<(String?, String?)>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AnotherTimeSheet(refix: refix, workerName: workerName),
    );

class _AnotherTimeSheet extends StatefulWidget {
  const _AnotherTimeSheet({required this.refix, required this.workerName});
  final Map refix;
  final String workerName;
  @override
  State<_AnotherTimeSheet> createState() => _AnotherTimeSheetState();
}

class _AnotherTimeSheetState extends State<_AnotherTimeSheet> {
  late final List<DateTime> _days = refixDays(DateTime.now(), widget.refix['window_until'] as String?);
  DateTime? _day;
  String? _slot;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final slots = _day == null ? timeSlots : openSlots(_day!, DateTime.now());
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(l.rfAnotherTitle, style: context.tt.titleLarge),
          const SizedBox(height: 4),
          Text(l.rfAnotherSub(widget.workerName), style: BC.subtle),
          const SizedBox(height: 14),
          Text(l.rfSheetDay, style: context.tt.titleMedium),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            ChoiceChip(selected: _day == null, label: Text(l.rfAnyTime, style: const TextStyle(fontSize: 16)), onSelected: (_) => setState(() => _day = null)),
            for (final d in _days)
              ChoiceChip(
                selected: _day == d,
                label: Text(dayText(l, d), style: const TextStyle(fontSize: 16)),
                onSelected: (_) => setState(() {
                  _day = d;
                  if (_slot != null && !openSlots(d, DateTime.now()).contains(_slot)) _slot = null;
                }),
              ),
          ]),
          const SizedBox(height: 14),
          Text(l.rfSheetTime, style: context.tt.titleMedium),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            ChoiceChip(selected: _slot == null, label: Text(l.rfAnyTime, style: const TextStyle(fontSize: 16)), onSelected: (_) => setState(() => _slot = null)),
            for (final s in slots)
              ChoiceChip(selected: _slot == s, label: Text(slotLabel(l, s), style: const TextStyle(fontSize: 16)), onSelected: (_) => setState(() => _slot = s)),
          ]),
          const SizedBox(height: 20),
          PrimaryButton(
            key: const ValueKey('rfAnotherSend'),
            icon: Icons.schedule_send_rounded,
            label: l.rfAskAnother,
            onPressed: () => Navigator.of(context).pop((_day == null ? null : _isoDay(_day!), _slot)),
          ),
        ]),
      ),
    );
  }
}

/// Customer: the re-fix card BEFORE the worker sets off - request sent (waiting for his time) / confirm his time /
/// scheduled / support is arranging it. After the journey starts the normal visit card takes over.
class RefixCustomerCard extends StatelessWidget {
  const RefixCustomerCard({super.key, required this.refix, required this.workerName, this.busy = false, this.onConfirm, this.onAnother, this.onCancel});
  final Map refix;
  final String workerName;
  final bool busy;
  final VoidCallback? onConfirm, onAnother, onCancel;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final phase = refix['phase'] as String?;
    final first = workerName.split(' ').first;
    final when = refixWhen(l, refix);
    late final IconData icon;
    late final Color color;
    late final String title;
    final body = <Widget>[];
    final actions = <Widget>[];
    switch (phase) {
      case 'waiting_customer':
        icon = Icons.event_available_rounded;
        color = BC.brand;
        title = l.rfProposedTitle(first);
        body.add(_BigTime(text: when, color: BC.brand));
        body.add(Text(l.rfProposedSub, style: BC.subtle));
        actions.add(PrimaryButton(key: const ValueKey('rfConfirmBtn'), big: true, color: BC.money, busy: busy, icon: Icons.check_circle_rounded, label: l.rfConfirm, onPressed: onConfirm));
        actions.add(SecondaryButton(key: const ValueKey('rfAnotherBtn'), icon: Icons.schedule_rounded, label: l.rfAskAnother, onPressed: busy ? null : onAnother));
      case 'scheduled':
        icon = Icons.event_rounded;
        color = BC.money;
        title = l.rfScheduledTitle;
        body.add(_BigTime(text: l.rfScheduledWith(when, first), color: BC.money));
        body.add(InfoBanner(icon: Icons.notifications_active_rounded, color: BC.info, text: l.rfReminderText));
        final from = DateTime.tryParse('${refix['start_from'] ?? ''}')?.toLocal();
        if (from != null && from.isAfter(DateTime.now())) body.add(Text(l.rfStartsFrom(first, clockText(from)), style: BC.subtle));
      case 'support':
        icon = Icons.support_agent_rounded;
        color = BC.pendingInk;
        title = l.rfSupportTitle;
        body.add(Text(
            switch (refix['escalation']) {
              'declined' => l.rfSupportDeclined(first, refixReasonLabel(l, refix['decline_reason'] as String?).toLowerCase()),
              'no_show' => l.rfSupportNoShow(first),
              'too_many_rounds' || 'window_passed' => l.rfSupportRounds,
              _ => l.rfSupportNoResponse(first),
            },
            style: const TextStyle(fontSize: 15, height: 1.4)));
      default: // waiting_worker
        icon = Icons.hourglass_top_rounded;
        color = BC.info;
        title = l.rfReqSentTitle(first);
        body.add(Text(l.rfReqSentSub(first), style: const TextStyle(fontSize: 15, height: 1.4)));
        final pref = refixPrefText(l, refix['pref'] as Map?);
        if (pref.isNotEmpty) body.add(Text(l.rfYouAsked(pref), style: BC.subtle));
        body.add(Text(l.rfReplyWithin(((refix['response_hours'] as num?) ?? 24).toInt()), style: BC.caption));
    }
    if (refix['can_cancel'] == true && onCancel != null) {
      actions.add(TextButton.icon(
        key: const ValueKey('rfCancelBtn'),
        onPressed: busy ? null : onCancel,
        icon: const Icon(Icons.cancel_outlined, color: BC.danger),
        label: Text(l.rfCancel, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: BC.danger)),
      ));
    }
    return Container(
      key: ValueKey('rfCustomerCard-$phase'),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(color: BC.card, borderRadius: BorderRadius.circular(BC.rLg), border: Border.all(color: color.withValues(alpha: 0.4), width: 1.5)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          IconBadge(icon, color: color, size: 44, solid: true),
          const SizedBox(width: 12),
          Expanded(child: Text(title, maxLines: 3, overflow: TextOverflow.ellipsis, style: context.tt.titleLarge)),
        ]),
        for (final w in body) ...[const SizedBox(height: 10), w],
        for (final w in actions) ...[const SizedBox(height: 10), w],
      ]),
    );
  }
}

/// The agreed / proposed time, big and bold (people check it at a glance).
class _BigTime extends StatelessWidget {
  const _BigTime({required this.text, required this.color});
  final String text;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(BC.r)),
        child: Row(children: [
          Icon(Icons.schedule_rounded, color: color),
          const SizedBox(width: 10),
          Expanded(child: Text(text, maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: color, height: 1.3))),
        ]),
      );
}

/// Worker home: a clear re-fix card at the top. A new request asks "Choose a time" / "Can't do it"; afterwards it says
/// what happens next (waiting for the customer / scheduled for ... / support has it) and opens the visit.
class RefixWorkerCard extends StatelessWidget {
  const RefixWorkerCard({super.key, required this.a, this.lang = 'hi', this.busy = false, this.onChoose, this.onDecline, this.onOpen});
  final Json a;
  final String lang;
  final bool busy;
  final VoidCallback? onChoose, onDecline, onOpen;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final rf = (a['refix'] as Map?) ?? const {};
    final phase = rf['phase'] as String? ?? 'scheduled';
    final customer = ((a['customer_name'] as String?) ?? '').split(' ').first;
    final problem = (rf['reason'] as String?) ?? '';
    final when = refixWhen(l, rf);
    final big = bigText(context, 1.2);
    final request = phase == 'waiting_worker';
    final color = request ? BC.brand : (phase == 'support' ? BC.inkSoft : BC.info);
    final String title;
    String? sub;
    switch (phase) {
      case 'waiting_worker':
        title = l.rfReqCardTitle(customer);
      case 'waiting_customer':
        title = l.rfWaitCustomer(customer);
        sub = l.rfYouSuggested(when);
      case 'support':
        title = l.refixBadge;
        sub = l.rfWorkerSupport;
      case 'scheduled':
        title = l.rfWorkerScheduledTitle(when);
        sub = rf['can_start'] == true ? l.rfGoNow : null;
      default:
        title = l.refixBadge;
    }
    final hours = () {
      final by = DateTime.tryParse('${rf['respond_by'] ?? ''}');
      if (by == null) return null;
      final h = by.difference(DateTime.now()).inMinutes;
      return h <= 0 ? null : (h / 60).ceil();
    }();
    return AppCard(
      key: ValueKey('rfWorkerCard-$phase'),
      color: color.withValues(alpha: 0.06),
      borderColor: color.withValues(alpha: 0.5),
      padding: const EdgeInsets.all(BC.pad),
      onTap: request ? null : onOpen,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          IconBadge(Icons.build_circle_rounded, color: color, size: 44, solid: true),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, maxLines: 3, overflow: TextOverflow.ellipsis, style: context.tt.titleMedium!.copyWith(fontWeight: FontWeight.w800)),
              Text('${(a['job'] as Map?)?['locality'] ?? ''} · ${l.rfFreeVisitShort}', maxLines: 2, overflow: TextOverflow.ellipsis, style: BC.caption),
            ]),
          ),
          ReadButton(text: [title, if (problem.isNotEmpty) l.rfReqCardProblem(problem), if (sub != null) sub].join('. '), lang: lang, size: 36),
        ]),
        if (request && problem.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(l.rfReqCardProblem(problem), maxLines: 4, overflow: TextOverflow.ellipsis, style: context.tt.bodyLarge),
        ],
        if (sub != null) ...[
          const SizedBox(height: 8),
          Text(sub, maxLines: 3, overflow: TextOverflow.ellipsis, style: BC.subtle),
        ],
        if (request) ...[
          if (hours != null) ...[
            const SizedBox(height: 8),
            Row(children: [
              const Icon(Icons.timer_outlined, size: 18, color: BC.pendingInk),
              const SizedBox(width: 6),
              Expanded(child: Text(l.rfReplyBy(hours), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: BC.pendingInk, fontWeight: FontWeight.w700))),
            ]),
          ],
          const SizedBox(height: 12),
          if (big) ...[
            PrimaryButton(key: const ValueKey('rfChooseBtn'), big: true, busy: busy, icon: Icons.event_available_rounded, label: l.rfChooseTime, onPressed: onChoose),
            const SizedBox(height: 8),
            SecondaryButton(key: const ValueKey('rfCantBtn'), icon: Icons.block_rounded, color: BC.danger, label: l.rfCantDo, onPressed: busy ? null : onDecline),
          ] else
            Row(children: [
              Expanded(flex: 3, child: PrimaryButton(key: const ValueKey('rfChooseBtn'), busy: busy, icon: Icons.event_available_rounded, label: l.rfChooseTime, onPressed: onChoose)),
              const SizedBox(width: 8),
              Expanded(flex: 2, child: SecondaryButton(key: const ValueKey('rfCantBtn'), color: BC.danger, label: l.rfCantDo, onPressed: busy ? null : onDecline)),
            ]),
        ] else ...[
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: SecondaryButton(expand: false, compact: true, icon: Icons.chevron_right_rounded, label: l.rfOpen, onPressed: onOpen),
          ),
        ],
      ]),
    );
  }
}
