import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mateo_app/main.dart';

void main() {
  test('legacy records gain stable IDs when saved again', () async {
    final dir = await Directory.systemTemp.createTemp('mateo-migration-');
    addTearDown(() => dir.delete(recursive: true));
    final store = ActivityStorage(documentsDirectory: () async => dir);
    final original = File('${dir.path}/mateo_activity_v1.json');
    await original.writeAsString(
      '{"version":1,"name":"Mateo","entries":[{"kind":"Sleep","start":"2026-10-17T12:00:00.000Z","end":null,"amount":null,"milk":"breast milk","side":"left","notes":"old record"}]}',
    );
    final first = await store.load();
    expect(first.entries.single.id, isNotEmpty);
    await store.save(first);
    final second = await store.load();
    expect(second.entries.single.id, first.entries.single.id);
    expect(second.entries.single.end, isNull);
    expect(second.entries.single.start.toUtc(), DateTime.utc(2026, 10, 17, 12));
    expect(second.entries.single.notes, 'old record');
  });
  test(
    'editor copies preserve ID and cloud revision without mutating record',
    () {
      final original = Entry(
        id: 'abc',
        revision: 7,
        kind: 'Bottle Feed',
        start: DateTime.utc(2026, 10, 17),
        amount: 3,
      );
      final draft = original.copy()..notes = 'updated';
      expect(draft.id, 'abc');
      expect(draft.revision, 7);
      expect(original.notes, '');
      final restored = Entry.fromJson(draft.toJson());
      expect(restored.revision, 7);
      expect(restored.id, 'abc');
      expect(restored.amount, 3);
    },
  );
  test('corrupted local data throws without replacing original', () async {
    final dir = await Directory.systemTemp.createTemp('mateo-corrupt-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/mateo_activity_v1.json');
    await file.writeAsString('not valid json');
    final store = ActivityStorage(documentsDirectory: () async => dir);
    await expectLater(store.load(), throwsFormatException);
    expect(await file.readAsString(), 'not valid json');
  });
  test('time labels switch at one hour', () {
    expect(timeAgo(const Duration(minutes: 59)), '59min ago');
    expect(timeAgo(const Duration(minutes: 60)), '1hr ago');
    expect(timeAgo(const Duration(minutes: 61)), '1hr 1min ago');
    expect(timeAgo(const Duration(minutes: 888)), '14hr 48min ago');
  });
}
