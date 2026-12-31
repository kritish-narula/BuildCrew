import 'package:buildcrew/core/theme.dart';
import 'package:buildcrew/l10n/gen/app_localizations.dart';
import 'package:buildcrew/widgets/refix_widgets.dart';
import 'package:buildcrew/widgets/schedule.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

/// Scheduled re-fix widgets: the worker's "Choose a time" sheet (window, past slots hidden) and the customer's cards.
Widget _app(Widget home) => MaterialApp(
      theme: buildTheme(),
      locale: const Locale('en'),
      supportedLocales: L.supportedLocales,
      localizationsDelegates: const [L.delegate, GlobalMaterialLocalizations.delegate, GlobalWidgetsLocalizations.delegate, GlobalCupertinoLocalizations.delegate],
      home: Scaffold(body: home),
    );

String _iso(DateTime t) => '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

void main() {
  group('days a re-fix can be put on', () {
    test('today .. the window end (request + 3 days)', () {
      final days = refixDays(DateTime(2027, 1, 5, 10, 0), '2027-01-08');
      expect(days, [DateTime(2027, 1, 5), DateTime(2027, 1, 6), DateTime(2027, 1, 7), DateTime(2027, 1, 8)]);
      expect(refixDays(DateTime(2027, 1, 5, 10, 0), '2027-01-06'), [DateTime(2027, 1, 5), DateTime(2027, 1, 6)]);
    });

    test('today drops out once no slot and no exact time is left (exact times end at 9 PM)', () {
      expect(refixDays(DateTime(2027, 1, 5, 20, 0), '2027-01-06').first, DateTime(2027, 1, 5), reason: '8:30 PM is still possible');
      expect(refixDays(DateTime(2027, 1, 5, 21, 0), '2027-01-08'), [DateTime(2027, 1, 6), DateTime(2027, 1, 7), DateTime(2027, 1, 8)]);
      expect(refixDays(DateTime(2027, 1, 8, 21, 0), '2027-01-08'), isEmpty, reason: 'the window is over');
    });

    test('a past slot of today is never offered (same rule as posting a job)', () {
      final now = DateTime(2027, 1, 5, 14, 10);
      expect(openSlots(DateTime(2027, 1, 5), now), ['afternoon', 'evening']);
      expect(openSlots(DateTime(2027, 1, 6), now), timeSlots);
    });
  });

  testWidgets('choose-time sheet: days stop at the window end; today shows only the slots still open; returns the pick', (t) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = today.add(const Duration(days: 1));
    final window = _iso(tomorrow);
    RefixPick? picked;
    await t.pumpWidget(_app(Builder(
      builder: (ctx) => TextButton(
        onPressed: () async => picked = await showRefixTimeSheet(ctx, refix: {'window_until': window, 'pref': null}, customerName: 'Priya'),
        child: const Text('open'),
      ),
    )));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    final l = L.of(t.element(find.byType(RefixTimeSheet)));
    expect(find.text(l.rfSheetTitle), findsOneWidget);
    // the window: never a day after it
    expect(find.byKey(ValueKey('rfDay-${_iso(tomorrow)}')), findsOneWidget);
    expect(find.byKey(ValueKey('rfDay-${_iso(tomorrow.add(const Duration(days: 1)))}')), findsNothing);
    // the first possible day is selected; its slot chips are exactly the ones still open (past ones of today hidden)
    final first = refixDays(now, window).first;
    final chips = find.descendant(of: find.byType(TimeChoice), matching: find.byType(ChoiceChip));
    final exact = exactTimes(first, DateTime.now()).isNotEmpty ? 1 : 0;
    expect(chips.evaluate().length, openSlots(first, DateTime.now()).length + exact);
    for (final s in timeSlots) {
      expect(find.text(slotLabel(l, s)).evaluate().isNotEmpty, openSlots(first, DateTime.now()).contains(s), reason: s);
    }
    // send does nothing until a time is picked; tomorrow morning is always possible
    await t.ensureVisible(find.byKey(const ValueKey('rfSendTime')));
    await t.tap(find.byKey(const ValueKey('rfSendTime')), warnIfMissed: false);
    await t.pumpAndSettle();
    expect(find.byType(RefixTimeSheet), findsOneWidget);
    expect(picked, isNull);
    await t.ensureVisible(find.byKey(ValueKey('rfDay-${_iso(tomorrow)}')));
    await t.tap(find.byKey(ValueKey('rfDay-${_iso(tomorrow)}')));
    await t.pumpAndSettle();
    await t.ensureVisible(find.text(slotLabel(l, 'morning')));
    await t.tap(find.text(slotLabel(l, 'morning')));
    await t.pumpAndSettle();
    await t.ensureVisible(find.byKey(const ValueKey('rfSendTime')));
    await t.tap(find.byKey(const ValueKey('rfSendTime')));
    await t.pumpAndSettle();
    expect(picked, isNotNull);
    expect(picked!.day, _iso(tomorrow));
    expect(picked!.slot, 'morning');
    expect(picked!.time, isNull);
  });

  testWidgets('choose-time sheet starts on the customer\'s wish', (t) async {
    final tomorrow = DateTime.now().add(const Duration(days: 1));
    final day2 = DateTime.now().add(const Duration(days: 2));
    await t.pumpWidget(_app(RefixTimeSheet(refix: {'window_until': _iso(day2), 'pref': {'date': _iso(day2), 'slot': 'evening'}}, customerName: 'Priya')));
    await t.pumpAndSettle();
    final l = L.of(t.element(find.byType(RefixTimeSheet)));
    expect(find.textContaining(l.rfSheetPref('Priya', '').split(':').first), findsOneWidget);
    expect(t.widget<ChoiceChip>(find.byKey(ValueKey('rfDay-${_iso(day2)}'))).selected, isTrue);
    expect(t.widget<ChoiceChip>(find.byKey(ValueKey('rfDay-${_iso(tomorrow)}'))).selected, isFalse);
  });

  testWidgets("can't-do-it sheet needs a reason and returns it with the note", (t) async {
    (String, String?)? out;
    await t.pumpWidget(_app(Builder(
      builder: (ctx) => TextButton(onPressed: () async => out = await showRefixDeclineSheet(ctx), child: const Text('open')),
    )));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('rfDeclineSend')));
    await t.pumpAndSettle();
    expect(out, isNull, reason: 'no reason picked yet');
    await t.tap(find.byKey(const ValueKey('rfReason-unwell')));
    await t.enterText(find.byType(TextField), 'fever');
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('rfDeclineSend')));
    await t.pumpAndSettle();
    expect(out, ('unwell', 'fever'));
  });

  group('customer card', () {
    final start = DateTime.now().add(const Duration(days: 1));
    final slotStart = DateTime(start.year, start.month, start.day, 8).toIso8601String();

    testWidgets('confirm card: the proposed time, Confirm and Ask for another time', (t) async {
      var confirmed = 0, another = 0, cancelled = 0;
      await t.pumpWidget(_app(SingleChildScrollView(
        child: RefixCustomerCard(
          refix: {'phase': 'waiting_customer', 'state': 'proposed', 'slot': 'morning', 'slot_start': slotStart, 'can_cancel': true},
          workerName: 'Ramesh Pawar',
          onConfirm: () => confirmed++,
          onAnother: () => another++,
          onCancel: () => cancelled++,
        ),
      )));
      await t.pumpAndSettle();
      final l = L.of(t.element(find.byType(RefixCustomerCard)));
      expect(find.text(l.rfProposedTitle('Ramesh')), findsOneWidget);
      expect(find.text(scheduleText(l, slotStart, 'morning')!), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('rfConfirmBtn')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('rfAnotherBtn')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('rfCancelBtn')));
      await t.pump();
      expect([confirmed, another, cancelled], [1, 1, 1]);
    });

    testWidgets('request sent: waiting for his time, no confirm button; scheduled: time + reminder', (t) async {
      await t.pumpWidget(_app(SingleChildScrollView(
        child: Column(children: [
          RefixCustomerCard(refix: const {'phase': 'waiting_worker', 'state': 'requested', 'response_hours': 24, 'can_cancel': true}, workerName: 'Ramesh Pawar', onCancel: () {}),
          RefixCustomerCard(refix: {'phase': 'scheduled', 'state': 'scheduled', 'slot': 'morning', 'slot_start': slotStart, 'can_cancel': false}, workerName: 'Ramesh Pawar'),
        ]),
      )));
      await t.pumpAndSettle();
      final l = L.of(t.element(find.byType(Column).first));
      expect(find.text(l.rfReqSentTitle('Ramesh')), findsOneWidget);
      expect(find.text(l.rfReplyWithin(24)), findsOneWidget);
      expect(find.byKey(const ValueKey('rfConfirmBtn')), findsNothing);
      expect(find.text(l.rfScheduledTitle), findsOneWidget);
      expect(find.text(l.rfScheduledWith(scheduleText(l, slotStart, 'morning')!, 'Ramesh')), findsOneWidget);
      expect(find.text(l.rfReminderText), findsOneWidget);
      expect(find.byKey(const ValueKey('rfCancelBtn')), findsOneWidget, reason: 'only the first card can still be cancelled');
    });
  });

  testWidgets('worker home card: a new request offers Choose a time and Can\'t do it', (t) async {
    var chose = 0, declined = 0;
    await t.pumpWidget(_app(SingleChildScrollView(
      child: RefixWorkerCard(
        a: {
          'id': 'a1', 'customer_name': 'Priya Sharma', 'job': {'locality': 'Kothrud'},
          'refix': {'phase': 'waiting_worker', 'state': 'requested', 'reason': 'Tap is leaking again',
            'respond_by': DateTime.now().add(const Duration(hours: 23, minutes: 30)).toIso8601String()},
        },
        onChoose: () => chose++,
        onDecline: () => declined++,
      ),
    )));
    await t.pumpAndSettle();
    final l = L.of(t.element(find.byType(RefixWorkerCard)));
    expect(find.text(l.rfReqCardTitle('Priya')), findsOneWidget);
    expect(find.text(l.rfReqCardProblem('Tap is leaking again')), findsOneWidget);
    expect(find.text(l.rfReplyBy(24)), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('rfChooseBtn')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('rfCantBtn')));
    await t.pump();
    expect([chose, declined], [1, 1]);
  });
}
