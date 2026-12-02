import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../core/theme.dart';
import '../l10n/gen/app_localizations.dart';
import 'common.dart' show timeAgo;

/// Start-time slots a customer can pick instead of an exact time: (start hour, end hour), local time.
const slotHours = <String, (int, int)>{'morning': (8, 11), 'afternoon': (12, 15), 'evening': (16, 19)};
const timeSlots = ['morning', 'afternoon', 'evening'];

String slotLabel(L l, String slot) => switch (slot) {
      'morning' => l.slotMorning,
      'afternoon' => l.slotAfternoon,
      'evening' => l.slotEvening,
      _ => l.slotExact,
    };

/// A slot can still be booked until it ends (so the 8-11 slot is open at 10:30), an exact time until it has passed.
bool slotStillOpen(String slot, DateTime day, DateTime now) {
  final end = slotHours[slot]!.$2;
  return DateTime(day.year, day.month, day.day, end).isAfter(now);
}

/// The slots that can still be picked on [day]: all of them on a later day; today only those not yet over
/// (at 2 PM: afternoon 12–3 and evening, never morning).
List<String> openSlots(DateTime day, DateTime now) => [for (final s in timeSlots) if (slotStillOpen(s, day, now)) s];

/// The next :00 or :30 after [now].
DateTime nextHalfHour(DateTime now) => DateTime(now.year, now.month, now.day, now.hour).add(Duration(minutes: now.minute < 30 ? 30 : 60));

/// When a slot job starts: the slot's start; for a slot already running today, the next half hour
/// (picked "Afternoon 12–3" at 2:10 PM -> 2:30 PM), never a time in the past.
DateTime slotStartAt(String slot, DateTime day, DateTime now) {
  final (from, to) = slotHours[slot]!;
  final start = DateTime(day.year, day.month, day.day, from);
  if (!start.isBefore(now)) return start;
  final next = nextHalfHour(now);
  return next.isBefore(DateTime(day.year, day.month, day.day, to)) ? next : now;
}

/// Hours an exact start time can be picked in (6 AM to 9 PM).
const exactFirstHour = 6, exactLastHour = 21;

/// Exact start times offered for [day], every 30 minutes. Today only times at least ~15 minutes from now
/// (at 2:10 PM the first one is 2:30 PM), so a past time can never be picked.
List<DateTime> exactTimes(DateTime day, DateTime now) {
  final earliest = nextHalfHour(now.add(const Duration(minutes: 15)));
  return [
    for (var m = exactFirstHour * 60; m <= exactLastHour * 60; m += 30)
      if (!DateTime(day.year, day.month, day.day).add(Duration(minutes: m)).isBefore(earliest)) DateTime(day.year, day.month, day.day).add(Duration(minutes: m)),
  ];
}

/// Locale used for every date the app prints (set from the app's language in `main.dart`), so Hindi screens
/// say "गुरु 3 दिस" and not "Thu 3 Dec".
String bcDateLocale = 'en';

/// `DateFormat(pattern)` in the app language; falls back to English when the language has no date data.
String fmtDate(String pattern, DateTime d) {
  try {
    return DateFormat(pattern, bcDateLocale).format(d);
  } catch (_) {
    return DateFormat(pattern, 'en_US').format(d); // en_US symbols are built into intl
  }
}

/// "Today" / "Tomorrow" / "Sat 30 Nov" (the year is added only when it is not this year).
String dayText(L l, DateTime at) {
  final now = DateTime.now();
  final diff = DateTime(at.year, at.month, at.day).difference(DateTime(now.year, now.month, now.day)).inDays;
  if (diff == 0) return l.today;
  if (diff == 1) return l.tomorrow;
  return fmtDate(at.year == now.year ? 'EEE d MMM' : 'EEE d MMM yyyy', at);
}

/// "9 AM" / "9:30 AM": the minutes only when there are some.
String clockText(DateTime at) => fmtDate(at.minute == 0 ? 'h a' : 'h:mm a', at);

/// "Today, 9 AM" / "Tomorrow, Morning 8-11" / "Sat 30 Nov, 4:30 PM". Null when the job has no schedule.
String? scheduleText(L l, String? iso, String? slot) {
  if (iso == null) return null;
  final at = DateTime.tryParse(iso)?.toLocal();
  if (at == null) return null;
  if (slot != null && slotHours.containsKey(slot)) {
    // a slot booked while it was already running ("Afternoon 12–3" at 2:10 PM) says from when
    final late = at.hour > slotHours[slot]!.$1 || (at.hour == slotHours[slot]!.$1 && at.minute > 0);
    final label = slotLabel(l, slot);
    return '${dayText(l, at)}, ${late ? l.schedSlotFrom(label, clockText(at)) : label}';
  }
  return '${dayText(l, at)}, ${clockText(at)}';
}

/// Any date the app stores (a date like 2026-11-30 or a full timestamp) as a human day: "Sat 30 Nov". Null if unreadable.
String? humanDate(L l, String? iso) {
  if (iso == null || iso.isEmpty) return null;
  final at = DateTime.tryParse(iso)?.toLocal();
  return at == null ? null : dayText(l, at);
}

/// "Jun 2026" for member-since style lines. Null if unreadable.
String? monthYear(String? iso) {
  if (iso == null || iso.isEmpty) return null;
  final at = DateTime.tryParse(iso)?.toLocal();
  return at == null ? null : fmtDate('MMM yyyy', at);
}

/// A timestamp as "Today, 9 AM" (job times, "paid on", "will be released on").
String? humanDateTime(L l, String? iso) {
  if (iso == null || iso.isEmpty) return null;
  final at = DateTime.tryParse(iso)?.toLocal();
  return at == null ? null : '${dayText(l, at)}, ${clockText(at)}';
}

/// "5 min ago" / "2 hr ago" / "yesterday" for messages and quotes. Null if unreadable.
String? agoText(L l, String? iso) {
  if (iso == null || iso.isEmpty) return null;
  final at = DateTime.tryParse(iso)?.toLocal();
  return at == null ? null : timeAgo(l, at);
}

/// One line with a clock icon: used on job cards for workers and customers. Renders nothing without a schedule.
class ScheduleLine extends StatelessWidget {
  const ScheduleLine({super.key, required this.iso, required this.slot, this.color = BC.inkSoft});
  final String? iso, slot;
  final Color color;
  @override
  Widget build(BuildContext context) {
    final text = scheduleText(L.of(context), iso, slot);
    if (text == null) return const SizedBox.shrink();
    return Row(children: [
      Icon(Icons.event_available_rounded, size: 16, color: color),
      const SizedBox(width: 4),
      Expanded(child: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: color))),
    ]);
  }
}

/// "3 masons needed" (English adds the plural s; other languages use the trade name as is).
String tradeCount(L l, String tradeName, int n) {
  final plural = l.localeName.startsWith('en') && n > 1 ? '${tradeName}s' : tradeName;
  return '$n $plural';
}

/// The "What time?" chips shared by posting and editing a job: only slots that are still open on [day]
/// (today after 2 PM: no morning), plus "Exact time", which opens a list of times that are still ahead.
class TimeChoice extends StatelessWidget {
  const TimeChoice({super.key, required this.day, required this.slot, required this.time, required this.onSlot, required this.onExact});
  final DateTime day;
  final String? slot;
  final TimeOfDay? time;
  final ValueChanged<String> onSlot;
  final ValueChanged<TimeOfDay> onExact;

  @override
  Widget build(BuildContext context) {
    final l = L.of(context);
    final now = DateTime.now();
    final open = openSlots(day, now);
    final times = exactTimes(day, now);
    if (open.isEmpty && times.isEmpty) return Text(l.schedNoSlotsToday, style: const TextStyle(color: BC.pendingInk, fontSize: 15));
    final exactText = slot == 'exact' && time != null ? clockText(DateTime(day.year, day.month, day.day, time!.hour, time!.minute)) : l.slotExact;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final s in open)
          ChoiceChip(selected: slot == s, onSelected: (_) => onSlot(s), label: Text(slotLabel(l, s), style: const TextStyle(fontSize: 16))),
        if (times.isNotEmpty)
          ChoiceChip(
            key: const ValueKey('exact-time'),
            selected: slot == 'exact',
            avatar: const Icon(Icons.access_time_rounded, size: 20),
            label: Text(exactText, style: const TextStyle(fontSize: 16)),
            onSelected: (_) async {
              final t = await pickExactTime(context, day, current: slot == 'exact' ? time : null);
              if (t != null) onExact(t);
            },
          ),
      ]),
      if (open.length < timeSlots.length) ...[
        const SizedBox(height: 8),
        Text(l.schedPastHidden(clockText(now)), style: BC.caption),
      ],
    ]);
  }
}

/// A bottom sheet of start times that are still ahead on [day], grouped into morning / afternoon / evening.
/// Null when closed without a choice.
Future<TimeOfDay?> pickExactTime(BuildContext context, DateTime day, {TimeOfDay? current}) {
  final times = exactTimes(day, DateTime.now());
  return showModalBottomSheet<TimeOfDay>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) {
      final l = L.of(ctx);
      final groups = <(String, List<DateTime>)>[
        (l.timeGroupMorning, [for (final t in times) if (t.hour < 12) t]),
        (l.timeGroupAfternoon, [for (final t in times) if (t.hour >= 12 && t.hour < 16) t]),
        (l.timeGroupEvening, [for (final t in times) if (t.hour >= 16) t]),
      ];
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.8),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(l.schedPickTimeTitle, style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(dayText(l, day), style: const TextStyle(color: BC.inkSoft, fontSize: 15)),
            for (final (title, list) in groups)
              if (list.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text(title, style: Theme.of(ctx).textTheme.titleMedium),
                const SizedBox(height: 8),
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final t in list)
                    ChoiceChip(
                      selected: current != null && current.hour == t.hour && current.minute == t.minute,
                      label: Text(clockText(t), style: const TextStyle(fontSize: 16, fontFeatures: BC.tabular)),
                      onSelected: (_) => Navigator.of(ctx).pop(TimeOfDay(hour: t.hour, minute: t.minute)),
                    ),
                ]),
              ],
          ]),
        ),
      );
    },
  );
}
