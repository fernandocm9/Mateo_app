part of 'main.dart';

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
        if (b.isAfter(a)) total += e.activeDuration(a, b).inSeconds / 3600;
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

class TrendsPage extends StatefulWidget {
  const TrendsPage({super.key, required this.entries});
  final List<Entry> entries;
  @override
  State<TrendsPage> createState() => _TrendsPageState();
}

class _TrendsPageState extends State<TrendsPage> {
  TrendMetric metric = TrendMetric.sleep;
  String value(double n) =>
      metric == TrendMetric.feeds ? n.round().toString() : n.toStringAsFixed(1);
  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final sunday = sundayOf(now);
    final previous = DateTime(sunday.year, sunday.month, sunday.day - 7);
    final current = weekValues(widget.entries, sunday, now, metric);
    final last = weekValues(widget.entries, previous, now, metric);
    final ceiling = math.max(
      1.0,
      [...current, ...last].fold<double>(0, (a, b) => math.max(a, b)) * 1.15,
    );
    final today = now.weekday % 7;
    final unit = switch (metric) {
      TrendMetric.sleep => 'hours',
      TrendMetric.feeds => 'feeds',
      TrendMetric.bottle => 'fl oz',
    };
    const days = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text('Trends', style: serif(36)),
        const SizedBox(height: 8),
        const Text(
          'This week compared with last week · Sunday–Saturday',
          style: TextStyle(color: Colors.white70),
        ),
        const SizedBox(height: 20),
        Wrap(
          spacing: 8,
          children: [
            for (final item in [
              (TrendMetric.sleep, 'Sleep'),
              (TrendMetric.feeds, 'Feedings'),
              (TrendMetric.bottle, 'Bottle amount'),
            ])
              ChoiceChip(
                label: Text(item.$2),
                selected: metric == item.$1,
                onSelected: (_) => setState(() => metric = item.$1),
              ),
          ],
        ),
        const SizedBox(height: 20),
        Text(
          '${dateText(sunday)} – ${dateText(DateTime(sunday.year, sunday.month, sunday.day + 6))}',
          style: serif(22),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 16,
          runSpacing: 8,
          children: [legend('Last week', blue), legend('This week', ice)],
        ),
        const SizedBox(height: 16),
        Text(
          'Daily total · $unit · scale 0–${ceiling.toStringAsFixed(1)}',
          style: const TextStyle(fontSize: 12, color: Colors.white70),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.fromLTRB(8, 18, 8, 12),
          decoration: BoxDecoration(
            color: surface,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            children: [
              SizedBox(
                height: 200,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (var i = 0; i < 7; i++)
                      Expanded(
                        child: Semantics(
                          label:
                              '${days[i]}, last week ${value(last[i])} $unit, this week ${i > today ? 'not yet' : '${value(current[i])} $unit'}',
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              bar(last[i], ceiling, blue),
                              const SizedBox(width: 3),
                              bar(i > today ? 0 : current[i], ceiling, ice),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const Divider(height: 1),
              const SizedBox(height: 8),
              Row(
                children: [
                  for (final day in days)
                    Expanded(
                      child: Text(
                        day,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'Today is partial. Future days are blank. ${metric == TrendMetric.sleep
              ? 'Sleep crossing midnight is split between days; running sleep is included up to now.'
              : metric == TrendMetric.feeds
              ? 'Each feeding counts once on its start date, including solids and combo feeds.'
              : 'Bottle and combo amounts are counted on their start date; missing amounts count as zero.'}',
          style: const TextStyle(fontSize: 13, color: Colors.white70),
        ),
        const SizedBox(height: 20),
        Text(
          'This week so far: ${value(current.fold(0.0, (a, b) => a + b))} $unit',
          style: serif(22),
        ),
        const SizedBox(height: 8),
        Text('Last full week: ${value(last.fold(0.0, (a, b) => a + b))} $unit'),
        const SizedBox(height: 20),
        if ([...last, ...current].every((n) => n == 0))
          const Padding(
            padding: EdgeInsets.only(bottom: 16),
            child: Text('No recorded data for this metric in these two weeks.'),
          ),
        Table(
          columnWidths: const {
            0: FlexColumnWidth(.8),
            1: FlexColumnWidth(),
            2: FlexColumnWidth(),
          },
          children: [
            const TableRow(
              children: [Text('Day'), Text('Last week'), Text('This week')],
            ),
            for (var i = 0; i < 7; i++)
              TableRow(
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text(days[i]),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text('${value(last[i])} $unit'),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text(i > today ? '—' : '${value(current[i])} $unit'),
                  ),
                ],
              ),
          ],
        ),
      ],
    );
  }

  Widget legend(String text, Color color) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(width: 12, height: 12, color: color),
      const SizedBox(width: 6),
      Text(text),
    ],
  );
  Widget bar(double n, double ceiling, Color color) => Flexible(
    child: Container(
      width: 16,
      height: n == 0 ? 0 : (n / ceiling * 190),
      decoration: BoxDecoration(
        color: color,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
      ),
    ),
  );
}
