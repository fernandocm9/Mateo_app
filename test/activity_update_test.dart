import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mateo_app/main.dart';

void main() {
  test('sleep resumes preserve the start and exclude pauses across days', () {
    final start = DateTime(2026, 10, 18, 23, 19);
    final sleep = Entry(
      kind: 'Sleep',
      start: start,
      end: start.add(const Duration(minutes: 40)),
    );
    sleep.resumeSleep(start.add(const Duration(minutes: 42)));
    sleep.end = start.add(const Duration(minutes: 52));
    sleep.resumeSleep(start.add(const Duration(minutes: 55)));
    sleep.end = start.add(const Duration(minutes: 65));
    final saved = Entry.fromJson(sleep.copy().toJson());
    expect(saved.start, start);
    expect(saved.duration, const Duration(hours: 1));
    final week = weekValues([saved], sundayOf(start), saved.end!, TrendMetric.sleep);
    expect(week[0], closeTo(40 / 60, 0.0001));
    expect(week[1], closeTo(20 / 60, 0.0001));
    saved.setDuration(const Duration(minutes: 15));
    expect(saved.duration, const Duration(minutes: 15));
  });

  test('weekly sleep spans Sunday and midnight correctly', () {
    final now = DateTime(2026, 10, 21, 12);
    final entries = [
      Entry(
        kind: 'Sleep',
        start: DateTime(2026, 10, 17, 23),
        end: DateTime(2026, 10, 18, 2),
      ),
      Entry(kind: 'Sleep', start: DateTime(2026, 10, 21, 11)),
    ];
    final values = weekValues(entries, sundayOf(now), now, TrendMetric.sleep);
    expect(values[0], 2);
    expect(values[3], 1);
    expect(values[6], 0);
  });
  test('bottles never count as timers even for legacy records', () {
    expect(Entry(kind: 'Bottle Feed', start: DateTime.now()).running, isFalse);
  });
  test(
    'invalid typed dates are rejected instead of rolling into next month',
    () {
      expect(parseEnteredTime('2026-02-30', '12:00'), isNull);
      expect(parseEnteredTime('2026-10-19', '24:00'), isNull);
      expect(
        parseEnteredTime('2026-10-19', '09:05'),
        DateTime(2026, 10, 19, 9, 5),
      );
    },
  );

  Future<void> openEditor(
    WidgetTester tester,
    String kind,
    void Function(Object?) result, {
    Future<Entry?> Function(Entry)? onStartTimer,
    Future<Entry?> Function(Entry, Entry)? onSwitchSide,
    Entry? initialEntry,
    bool isNew = true,
  }) async {
    final now = DateTime.now();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                final value = await showModalBottomSheet<Object>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => EntryEditor(
                    entry:
                        initialEntry ?? Entry(kind: kind, start: now, end: now),
                    isNew: isNew,
                    onSwitchSide: onSwitchSide ?? (_, next) async => next,
                    onStartTimer: onStartTimer ?? (entry) async => entry.copy(),
                  ),
                );
                result(value);
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets('switching sides closes and starts adjacent feeds', (tester) async {
    final finished = <Entry>[];
    final started = <Entry>[];
    await openEditor(tester, 'Breastfeed', (_) {},
      onSwitchSide: (previous, next) async {
        finished.add(previous);
        started.add(next);
        return next;
      },
    );
    for (final label in ['Start Timer', 'left', 'right', 'right', 'left']) {
      await tester.ensureVisible(find.text(label));
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    expect(finished.map((e) => e.side), ['left', 'right']);
    expect(started.map((e) => e.side), ['right', 'left']);
    expect(finished.last.id, started.first.id);
    for (var i = 0; i < 2; i++) {
      expect(finished[i].end, started[i].start);
      expect(finished[i].id, isNot(started[i].id));
      expect(started[i].running, isTrue);
    }
    expect(find.text('Stop Timer'), findsOneWidget);
  });

  testWidgets('opening and cancelling a draft does not start an activity', (
    tester,
  ) async {
    Object? result = 'not closed';
    await openEditor(tester, 'Sleep', (value) => result = value);
    expect(find.text('Start Timer'), findsOneWidget);
    expect(find.text('Stop Timer'), findsNothing);
    await tester.pump(const Duration(seconds: 10));
    expect(find.text('Start Timer'), findsOneWidget);
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });
  for (final kind in ['Sleep', 'Breastfeed', 'Combo Feed']) {
    testWidgets(
      '$kind start keeps the same editor open and Save uses the saved record',
      (tester) async {
        Object? result = 'not closed';
        var writes = 0;
        Entry? saved;
        await openEditor(
          tester,
          kind,
          (value) => result = value,
          onStartTimer: (entry) async {
            writes++;
            saved = Entry.fromJson({...entry.toJson(), 'revision': 1});
            return saved;
          },
        );
        final editorState = tester.state(find.byType(EntryEditor));
        await tester.tap(find.text('Start Timer'));
        await tester.pumpAndSettle();
        expect(writes, 1);
        expect(saved!.running, isTrue);
        expect(result, 'not closed');
        expect(tester.state(find.byType(EntryEditor)), same(editorState));
        expect(find.text('Stop Timer'), findsOneWidget);
        await tester.pump(const Duration(seconds: 2));
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(result, isA<Entry>());
        expect((result as Entry).id, saved!.id);
        expect((result as Entry).revision, 1);
        expect(writes, 1);
      },
    );
  }
  testWidgets(
    'pending start ignores repeated taps and failed save keeps draft open',
    (tester) async {
      final pending = Completer<Entry?>();
      var writes = 0;
      Object? result = 'not closed';
      await openEditor(
        tester,
        'Sleep',
        (value) => result = value,
        onStartTimer: (entry) {
          writes++;
          return pending.future;
        },
      );
      await tester.tap(find.text('Start Timer'));
      await tester.pump();
      expect(find.text('Starting…'), findsOneWidget);
      await tester.tap(find.text('Starting…'), warnIfMissed: false);
      await tester.pump();
      expect(writes, 1);
      pending.complete(null);
      await tester.pumpAndSettle();
      expect(result, 'not closed');
      expect(find.text('Start Timer'), findsOneWidget);
      expect(find.text('Stop Timer'), findsNothing);
      await tester.tap(find.byTooltip('Cancel'));
      await tester.pumpAndSettle();
      expect(result, isNull);
    },
  );
  testWidgets('closing after start leaves the saved timer running', (
    tester,
  ) async {
    Entry? saved;
    Object? result = 'not closed';
    await openEditor(
      tester,
      'Sleep',
      (value) => result = value,
      onStartTimer: (entry) async {
        saved = entry.copy();
        return saved;
      },
    );
    await tester.tap(find.text('Start Timer'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(saved!.running, isTrue);
  });
  testWidgets('stop after in-place start returns the same saved record', (
    tester,
  ) async {
    Entry? saved;
    Object? result;
    await openEditor(
      tester,
      'Sleep',
      (value) => result = value,
      onStartTimer: (entry) async {
        saved = Entry.fromJson({...entry.toJson(), 'revision': 1});
        return saved;
      },
    );
    await tester.tap(find.text('Start Timer'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(find.text('Stop Timer'));
    await tester.pumpAndSettle();
    expect(result, isA<TimerChange>());
    final stopped = (result as TimerChange).entry;
    expect(stopped.id, saved!.id);
    expect(stopped.revision, 1);
    expect(stopped.running, isFalse);
  });
  testWidgets('resume keeps editor and notes', (tester) async {
    final now = DateTime.now();
    final entry = Entry(
      kind: 'Sleep',
      start: now.subtract(const Duration(minutes: 10)),
      end: now.subtract(const Duration(minutes: 2)),
      notes: 'Keep these notes',
      revision: 3,
    );
    Object? result = 'not closed';
    await openEditor(
      tester,
      'Sleep',
      (value) => result = value,
      initialEntry: entry,
      isNew: false,
      onStartTimer: (value) async =>
          Entry.fromJson({...value.toJson(), 'revision': 4}),
    );
    final editorState = tester.state(find.byType(EntryEditor));
    await tester.tap(find.text('Resume Timer'));
    await tester.pumpAndSettle();
    expect(result, 'not closed');
    expect(tester.state(find.byType(EntryEditor)), same(editorState));
    expect(find.text('Stop Timer'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect((result as Entry).start, entry.start);
    expect((result as Entry).pauses.single.start, entry.end);
    expect((result as Entry).notes, 'Keep these notes');
    expect((result as Entry).revision, 4);
  });
  testWidgets('bottle editor has no timer or end-time field', (tester) async {
    await openEditor(tester, 'Bottle Feed', (_) {});
    expect(find.text('Start Timer'), findsNothing);
    expect(find.text('Total Time'), findsNothing);
    expect(find.text('End Time'), findsNothing);
    expect(find.text('Amount'), findsOneWidget);
    await tester.tap(find.byTooltip('Cancel'));
    await tester.pumpAndSettle();
  });
}
