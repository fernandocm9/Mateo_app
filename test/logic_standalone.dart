String newRecordId() => 'test-id';
class Entry {
  Entry({
    String? id,
    this.revision = 0,
    required this.kind,
    required this.start,
    this.end,
    this.amount,
    this.milk = 'breast milk',
    this.side = 'left',
    this.notes = '',
  }) : id = id ?? newRecordId();
  final String id;
  final int revision;
  String kind, milk, side, notes;
  DateTime start;
  DateTime? end;
  double? amount;
  bool get isSleep => kind == 'Sleep';
  bool get timed => isSleep || kind == 'Breastfeed' || kind == 'Combo Feed';
  bool get running => timed && end == null;
  Duration get duration => (end ?? DateTime.now()).difference(start);
  Entry copy() => Entry(
    id: id,
    revision: revision,
    kind: kind,
    start: start,
    end: end,
    amount: amount,
    milk: milk,
    side: side,
    notes: notes,
  );

  Map<String, Object?> toJson() => {
    'id': id, 'revision': revision,
    'kind': kind,
    // Store absolute timestamps so running timers survive process termination.
    'start': start.toUtc().toIso8601String(),
    'end': end?.toUtc().toIso8601String(),
    'amount': amount,
    'milk': milk,
    'side': side,
    'notes': notes,
  };

  factory Entry.fromJson(Map<String, dynamic> json) {
    final kind = json['kind'];
    final start = DateTime.parse(json['start'] as String).toLocal();
    final end = json['end'] == null
        ? null
        : DateTime.parse(json['end'] as String).toLocal();
    final amount = (json['amount'] as num?)?.toDouble();
    if (![
          'Sleep',
          'Breastfeed',
          'Bottle Feed',
          'Solids',
          'Combo Feed',
        ].contains(kind) ||
        (end != null && end.isBefore(start)) ||
        (amount != null && (!amount.isFinite || amount <= 0))) {
      throw const FormatException('Invalid activity record.');
    }
    return Entry(
      id: json['id'] as String?,
      revision: json['revision'] as int? ?? 0,
      kind: kind as String,
      start: start,
      end: end,
      amount: amount,
      milk: json['milk'] as String,
      side: json['side'] as String,
      notes: json['notes'] as String,
    );
  }
}

DateTime? parseEnteredTime(String date, String time) {
  final d = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(date.trim());
  final t = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch(time.trim());
  if (d == null || t == null) return null;
  final y = int.parse(d[1]!);
  final m = int.parse(d[2]!);
  final day = int.parse(d[3]!);
  final h = int.parse(t[1]!);
  final min = int.parse(t[2]!);
  if (y < 2000 || m < 1 || m > 12 || day < 1 || day > 31 || h > 23 || min > 59)
    return null;
  final value = DateTime(y, m, day, h, min);
  if (value.year != y ||
      value.month != m ||
      value.day != day ||
      value.hour != h ||
      value.minute != min)
    return null;
  return value;
}

DateTime sundayOf(DateTime now) =>
    DateTime(now.year, now.month, now.day - now.weekday % 7);

enum TrendMetric { sleep, feeds, bottle }

// Calendar boundaries use local dates, including 23/25-hour DST days.
List<double> weekValues(
  List<Entry> entries,
  DateTime sunday,
  DateTime now,
  TrendMetric metric,
) {
  return List.generate(7, (index) {
    final start = DateTime(sunday.year, sunday.month, sunday.day + index);
    var end = DateTime(sunday.year, sunday.month, sunday.day + index + 1);
    if (start.isAfter(now)) return 0.0;
    if (end.isAfter(now)) end = now;
    var total = 0.0;
    for (final e in entries) {
      if (metric == TrendMetric.sleep) {
        if (!e.isSleep) continue;
        final stop = e.end ?? now;
        final a = e.start.isAfter(start) ? e.start : start;
        final b = stop.isBefore(end) ? stop : end;
        if (b.isAfter(a)) total += b.difference(a).inSeconds / 3600;
      } else if (!e.start.isBefore(start) && e.start.isBefore(end)) {
        if (metric == TrendMetric.feeds && !e.isSleep) total += 1;
        if (metric == TrendMetric.bottle &&
            (e.kind == 'Bottle Feed' || e.kind == 'Combo Feed'))
          total += e.amount ?? 0;
      }
    }
    return total;
  });
}


void expect(bool ok, String name) { if (!ok) throw StateError(name); print('PASS $name'); }
void main() {
  final now = DateTime(2026,10,21,12);
  final sun = sundayOf(now);
  expect(sun == DateTime(2026,10,18), 'Sunday week boundary');
  expect(sundayOf(DateTime(2026,10,18,23)) == sun, 'Sunday belongs to new week');
  final entries = [
    Entry(kind:'Sleep',start:DateTime(2026,10,17,23),end:DateTime(2026,10,18,2)),
    Entry(kind:'Sleep',start:DateTime(2026,10,20,23),end:DateTime(2026,10,21,1)),
    Entry(kind:'Sleep',start:DateTime(2026,10,21,11)),
    Entry(kind:'Bottle Feed',start:DateTime(2026,10,19,9),amount:3),
    Entry(kind:'Combo Feed',start:DateTime(2026,10,19,10),end:DateTime(2026,10,19,10,20),amount:2),
    Entry(kind:'Solids',start:DateTime(2026,10,19,11),end:DateTime(2026,10,19,11)),
  ];
  final sleep=weekValues(entries,sun,now,TrendMetric.sleep);
  expect(sleep[0]==2 && sleep[2]==1 && sleep[3]==2, 'Sleep split at midnight and active sleep included');
  expect(weekValues(entries,DateTime(2026,10,11),now,TrendMetric.sleep)[6]==1, 'Previous week receives pre-Sunday overlap');
  expect(weekValues(entries,sun,now,TrendMetric.feeds)[1]==3,'Feeding count includes combo and solids once');
  expect(weekValues(entries,sun,now,TrendMetric.bottle)[1]==5,'Bottle ounces includes combo');
  expect(!entries[3].running && !entries[3].timed,'Legacy null-end bottle is not a timer');
  expect(entries[2].running,'Sleep is a running timer');
  expect(parseEnteredTime('2026-02-30','12:00')==null,'Reject invalid calendar date');
  expect(parseEnteredTime('2026-10-19','24:00')==null,'Reject invalid clock time');
  expect(parseEnteredTime('2026-10-19','9:05')==DateTime(2026,10,19,9,5),'Typed date and time');
  final dst=weekValues([Entry(kind:'Sleep',start:DateTime(2026,11,1),end:DateTime(2026,11,2))],DateTime(2026,11,1),DateTime(2026,11,3),TrendMetric.sleep);
  expect(dst[0]==25,'Fall DST day counts 25 actual hours');
}
