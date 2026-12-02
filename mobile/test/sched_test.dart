import 'package:buildcrew/core/theme.dart';
import 'package:buildcrew/l10n/gen/app_localizations.dart';
import 'package:buildcrew/widgets/schedule.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(Widget home) => MaterialApp(
      theme: buildTheme(),
      locale: const Locale('en'),
      supportedLocales: L.supportedLocales,
      localizationsDelegates: const [L.delegate, GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      home: Scaffold(body: home),
    );

void main() {
  final day = DateTime(2026, 12, 2);
  final tomorrow = DateTime(2026, 12, 3);

  group('posting for today at 2 PM', () {
    final now = DateTime(2026, 12, 2, 14, 0);

    test('morning is gone, the running afternoon slot and the evening stay', () {
      expect(openSlots(day, now), ['afternoon', 'evening']);
      expect(openSlots(tomorrow, now), ['morning', 'afternoon', 'evening']);
      expect(openSlots(day, DateTime(2026, 12, 2, 19, 5)), isEmpty);
    });

    test('exact times start after now (at least ~15 min ahead), tomorrow starts at 6 AM', () {
      final today = exactTimes(day, DateTime(2026, 12, 2, 14, 10));
      expect(today.first, DateTime(2026, 12, 2, 14, 30));
      expect(today.every((t) => t.isAfter(DateTime(2026, 12, 2, 14, 10))), isTrue);
      expect(today.last, DateTime(2026, 12, 2, 21, 0));
      expect(exactTimes(day, DateTime(2026, 12, 2, 14, 20)).first, DateTime(2026, 12, 2, 15, 0));
      expect(exactTimes(tomorrow, now).first, DateTime(2026, 12, 3, 6, 0));
      expect(exactTimes(day, DateTime(2026, 12, 2, 20, 50)), isEmpty);
    });

    test('a slot that is already running starts at the next half hour, never in the past', () {
      expect(slotStartAt('afternoon', day, DateTime(2026, 12, 2, 14, 10)), DateTime(2026, 12, 2, 14, 30));
      expect(slotStartAt('evening', day, DateTime(2026, 12, 2, 14, 10)), DateTime(2026, 12, 2, 16, 0));
      expect(slotStartAt('morning', tomorrow, now), DateTime(2026, 12, 3, 8, 0));
      final late = slotStartAt('afternoon', day, DateTime(2026, 12, 2, 14, 50));
      expect(late.isBefore(DateTime(2026, 12, 2, 14, 50)), isFalse);
    });
  });

  testWidgets('the exact-time sheet only lists times that are still ahead and returns the pick', (t) async {
    TimeOfDay? picked;
    final later = DateTime.now().add(const Duration(days: 1));
    final d = DateTime(later.year, later.month, later.day);
    await t.pumpWidget(_app(Builder(
      builder: (ctx) => TextButton(onPressed: () async => picked = await pickExactTime(ctx, d), child: const Text('open')),
    )));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.text('Pick a start time'), findsOneWidget);
    expect(find.text('Morning'), findsOneWidget);
    expect(find.text('6 AM'), findsOneWidget);
    await t.tap(find.text('6 AM'));
    await t.pumpAndSettle();
    expect(picked, const TimeOfDay(hour: 6, minute: 0));
  });

  testWidgets('TimeChoice on a later day shows all three slots and no "hidden" note', (t) async {
    final later = DateTime.now().add(const Duration(days: 2));
    String? slot;
    await t.pumpWidget(_app(TimeChoice(day: DateTime(later.year, later.month, later.day), slot: null, time: null, onSlot: (s) => slot = s, onExact: (_) {})));
    expect(find.byType(ChoiceChip), findsNWidgets(4));
    expect(find.textContaining('not shown'), findsNothing);
    await t.tap(find.byType(ChoiceChip).first);
    expect(slot, 'morning');
  });
}
