import 'dart:async';
import 'dart:math' as math;

import 'package:buildcrew/core/poller.dart';
import 'package:buildcrew/core/theme.dart';
import 'package:buildcrew/widgets/common.dart';
import 'package:buildcrew/widgets/schedule.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

double _lum(Color c) {
  double f(double v) => v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
}

double _contrast(Color a, Color b) {
  final x = _lum(a), y = _lum(b);
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
}

void main() {
  test('text colours pass WCAG AA (4.5:1); the bright brand orange passes AA for large/bold text (3:1)', () {
    // the owner chose the brighter #EA580C; button labels on it are bold and large, so 3:1 applies
    expect(_contrast(Colors.white, BC.brand), greaterThanOrEqualTo(3.0));
    expect(_contrast(Colors.white, BC.inkMuted), greaterThanOrEqualTo(4.5));
    expect(_contrast(Colors.white, BC.closed), greaterThanOrEqualTo(4.5));
    expect(_contrast(BC.pendingInk, BC.pendingSoft), greaterThanOrEqualTo(4.5));
  });

  testWidgets('PrimaryButton ignores a second tap while its async handler is still running', (tester) async {
    var calls = 0;
    final done = Completer<void>();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PrimaryButton(
          label: 'Go',
          onPressed: () async {
            calls++;
            await done.future;
          },
        ),
      ),
    ));
    await tester.tap(find.text('Go'));
    await tester.pump();
    await tester.tap(find.text('Go'), warnIfMissed: false);
    await tester.pump();
    expect(calls, 1);
    done.complete();
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Go'));
    await tester.pump();
    expect(calls, 2, reason: 'the button works again once the handler has finished');
  });

  testWidgets('SecondaryButton with a plain (sync) handler still fires every tap', (tester) async {
    var calls = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SecondaryButton(label: 'Plain', onPressed: () => calls++))));
    await tester.tap(find.text('Plain'));
    await tester.tap(find.text('Plain'));
    expect(calls, 2);
  });

  test('sameData compares payloads by value', () {
    expect(sameData({'a': [1, 2], 'b': 'x'}, {'a': [1, 2], 'b': 'x'}), isTrue);
    expect(sameData({'a': [1, 2]}, {'a': [1, 3]}), isFalse);
    expect(sameData(null, null), isFalse);
  });

  test('fmtDate falls back to English for a language without date data', () {
    final old = bcDateLocale;
    bcDateLocale = 'zz_not_a_locale';
    expect(fmtDate('d MMM', DateTime(2026, 12, 3)), '3 Dec');
    bcDateLocale = old;
  });
}
