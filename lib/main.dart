import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'package:firebase_core/firebase_core.dart';

import 'firebase_options.dart';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
part 'cloud_sync.dart';
part 'trends.dart';

const background = Color(0xFF232735);
const surface = Color(0xFF2B303C);
const line = Color(0xFF606A7C);
const yellow = Color(0xFFFFD34F);
const ice = Color(0xFFB9E3EF);
const blue = Color(0xFF507CAB);
const orange = Color(0xFFFF641D);
TextStyle serif(double size, [Color color = Colors.white]) => TextStyle(
  fontFamily: 'Baskerville',
  fontFamilyFallback: const ['Georgia', 'serif'],
  fontSize: size,
  color: color,
  height: 1.1,
);
String clock(DateTime d) =>
    '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
String timeAgo(Duration elapsed) {
  final minutes = math.max(0, elapsed.inMinutes);
  if (minutes < 60) return '${minutes}min ago';
  final hours = minutes ~/ 60;
  final remainingMinutes = minutes % 60;
  return remainingMinutes == 0
      ? '${hours}hr ago'
      : '${hours}hr ${remainingMinutes}min ago';
}

String durationText(Duration d) {
  final seconds = math.max(0, d.inSeconds);
  if (seconds >= 3600) return '${seconds ~/ 3600}h ${(seconds % 3600) ~/ 60}m';
  return '${seconds ~/ 60}m ${seconds % 60}s';
}

String dateText(DateTime d) {
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${days[d.weekday - 1]}, ${months[d.month - 1]} ${d.day}';
}

String entryTime(DateTime d) {
  final label = timestamp(d);
  return label.startsWith('Today ') ? clock(d) : label;
}

String timestamp(DateTime d) {
  final now = DateTime.now();
  final today = d.year == now.year && d.month == now.month && d.day == now.day;
  return '${today ? 'Today' : '${d.month}/${d.day}'} ${clock(d)}';
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle.light);
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Mateo',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      brightness: Brightness.dark,
      useMaterial3: true,
      scaffoldBackgroundColor: background,
      colorScheme: const ColorScheme.dark(
        primary: ice,
        secondary: yellow,
        surface: surface,
      ),
      dividerColor: line,
      dividerTheme: const DividerThemeData(
        color: line,
        thickness: 0.8,
        space: 1,
      ),
      textTheme: const TextTheme(
        bodyMedium: TextStyle(fontSize: 16, color: Colors.white),
      ),
      snackBarTheme: const SnackBarThemeData(backgroundColor: blue),
    ),
    home: const SyncGate(),
  );
}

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
    this.pauses = const [],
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
  List<DateTimeRange> pauses;

  Duration get duration => activeDuration(start, end ?? DateTime.now());

  Duration activeDuration(DateTime from, DateTime until) {
    var elapsed = until.difference(from);
    for (final pause in pauses) {
      final a = pause.start.isAfter(from) ? pause.start : from;
      final b = pause.end.isBefore(until) ? pause.end : until;
      if (b.isAfter(a)) elapsed -= b.difference(a);
    }
    return elapsed;
  }

  void resumeSleep(DateTime now) {
    final stopped = end!;
    // A manually shortened end can fall inside an earlier pause.
    pauses = [
      for (final pause in pauses)
        if (pause.start.isBefore(stopped))
          DateTimeRange(
            start: pause.start,
            end: pause.end.isBefore(stopped) ? pause.end : stopped,
          ),
      if (now.isAfter(stopped)) DateTimeRange(start: stopped, end: now),
    ];
    end = null;
  }

  void setDuration(Duration value) {
    final stop = end ?? DateTime.now();
    var candidate = stop.subtract(value);
    for (final pause in pauses.reversed) {
      final until = pause.end.isBefore(stop) ? pause.end : stop;
      if (until.isAfter(candidate) && until.isAfter(pause.start)) {
        candidate = candidate.subtract(until.difference(pause.start));
      }
    }
    start = candidate;
  }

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
    pauses: pauses,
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
    if (pauses.isNotEmpty)
      'pauses': [
        for (final pause in pauses)
          {
            'start': pause.start.toUtc().toIso8601String(),
            'end': pause.end.toUtc().toIso8601String(),
          },
      ],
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
      pauses: [
        for (final pause in json['pauses'] as List? ?? const [])
          DateTimeRange(
            start: DateTime.parse(pause['start'] as String).toLocal(),
            end: DateTime.parse(pause['end'] as String).toLocal(),
          ),
      ],
    );
  }
}

class SavedActivity {
  SavedActivity({required this.name, required this.entries});
  final String name;
  final List<Entry> entries;

  factory SavedActivity.decode(String contents) {
    final json = jsonDecode(contents) as Map<String, dynamic>;
    if (json['version'] != 1) {
      throw const FormatException('Unsupported saved-data version.');
    }
    final name = json['name'] as String;
    if (name.trim().isEmpty) throw const FormatException('Missing baby name.');
    final entries = (json['entries'] as List<dynamic>)
        .map((item) => Entry.fromJson(item as Map<String, dynamic>))
        .toList();
    return SavedActivity(name: name, entries: entries);
  }

  String encode() => jsonEncode({
    'version': 1,
    'name': name,
    'entries': entries.map((e) => e.toJson()).toList(),
  });
}

class ActivityStorage {
  // One small JSON file is enough for this app's current data model.
  // The directory is application documents, not a disposable cache.
  final Future<Directory> Function() documentsDirectory;
  ActivityStorage({Future<Directory> Function()? documentsDirectory})
    : documentsDirectory =
          documentsDirectory ?? getApplicationDocumentsDirectory;

  Future<File> _file() async {
    final directory = await documentsDirectory();
    await directory.create(recursive: true);
    return File('${directory.path}/mateo_activity_v1.json');
  }

  Future<SavedActivity> load() async {
    final file = await _file();
    if (!await file.exists()) {
      return SavedActivity(name: 'Mateo', entries: []);
    }
    // A failed read never silently becomes empty data. The UI blocks writes
    // until loading succeeds, preserving the original file for recovery.
    return SavedActivity.decode(await file.readAsString());
  }

  Future<void> save(SavedActivity data) async {
    final contents = data.encode();
    SavedActivity.decode(contents); // Validate before touching saved data.
    final file = await _file();
    final temporary = File('${file.path}.tmp');
    // On iOS/Android, same-directory rename replaces the old file atomically.
    // Flush the complete new document before replacing the previous version.
    await temporary.writeAsString(contents, flush: true);
    await temporary.rename(file.path);
  }
}

class ActivityPage extends StatefulWidget {
  const ActivityPage({super.key, this.cloud, this.onSignIn});
  final CloudStore? cloud;
  final VoidCallback? onSignIn;
  @override
  State<ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<ActivityPage>
    with WidgetsBindingObserver {
  final List<Entry> entries = [];
  final storage = ActivityStorage();
  StreamSubscription? recordsSubscription, babySubscription;
  int refreshGeneration = 0;
  String? cloudNotice;

  Future<void> refreshCloud() async {
    if (widget.cloud == null || !mounted) return;
    final generation = ++refreshGeneration;
    try {
      final data = await widget.cloud!.load();
      if (!mounted || generation != refreshGeneration || saving) return;
      setState(() {
        entries
          ..clear()
          ..addAll(data.entries);
        babyName = data.name;
        cloudNotice = null;
        loading = false;
        loadError = null;
      });
      await syncLiveActivities();
    } catch (e) {
      if (mounted && generation == refreshGeneration) {
        setState(() => cloudNotice = syncError(e));
      }
    }
  }

  static const liveChannel = MethodChannel('mateo/live_activities');
  Future<void> liveQueue = Future<void>.value();
  String? liveNotice;

  Future<void> syncLiveActivities() {
    if (!Platform.isIOS || loading || loadError != null)
      return Future<void>.value();
    final payload = {
      'name': babyName,
      if (widget.cloud != null) 'babyId': widget.cloud!.babyId,
      'timers': entries
          .where((e) => e.running)
          .map(
            (e) => {
              'id': '${widget.cloud?.babyId ?? 'local'}_${e.id}',
              'kind': e.kind,
              'start': e.start.millisecondsSinceEpoch / 1000.0,
              'side': e.side,
            },
          )
          .toList(),
    };
    // Serialize snapshots so a stop cannot race an earlier start.
    liveQueue = liveQueue.then((_) async {
      if (!mounted) return;
      String? notice;
      try {
        final response = await liveChannel.invokeMapMethod<String, dynamic>(
          'sync',
          payload,
        );
        notice = response?['warning'] as String?;
      } on MissingPluginException {
        notice =
            'Live Activities need the iOS setup. Your activity data is saved.';
      } on PlatformException catch (error) {
        notice =
            error.message ??
            'Live Activity could not update. Your data is saved.';
      } catch (error) {
        notice = 'Live Activity could not update. Your data is saved.';
        debugPrint('Live Activity error: $error');
      }
      if (mounted) setState(() => liveNotice = notice);
    });
    return liveQueue;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !loading) {
      refreshCloud();
      // Let UIKit finish foregrounding before requesting a local Live Activity.
      Future<void>.delayed(const Duration(milliseconds: 400), () {
        if (mounted &&
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed)
          syncLiveActivities();
      });
      if (mounted) setState(() {});
    }
  }

  bool loading = true, saving = false;
  String? loadError;
  Timer? ticker;
  int tab = 0;
  String babyName = 'Mateo';
  bool feedExpanded = true, sleepExpanded = true;
  static const tabs = ['Activity', 'History', 'Trends', 'Guides', 'Account'];
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    loadSavedData();
    if (widget.cloud != null) {
      recordsSubscription = widget.cloud!.records.snapshots().listen(
        (_) => refreshCloud(),
        onError: (Object e) {
          if (mounted) setState(() => cloudNotice = syncError(e));
        },
      );
      babySubscription = widget.cloud!.baby.snapshots().listen(
        (_) => refreshCloud(),
        onError: (Object e) {
          if (mounted) setState(() => cloudNotice = syncError(e));
        },
      );
    }
    ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> loadSavedData() async {
    setState(() {
      loading = true;
      loadError = null;
    });
    try {
      final data = widget.cloud == null
          ? await storage.load()
          : await widget.cloud!.load();
      if (widget.cloud == null) await storage.save(data);
      if (!mounted) return;
      setState(() {
        entries
          ..clear()
          ..addAll(data.entries);
        babyName = data.name;
        loading = false;
      });
      await syncLiveActivities();
    } catch (error, stack) {
      debugPrint('Could not load activity data: $error\n$stack');
      if (!mounted) return;
      setState(() {
        loading = false;
        loadError = widget.cloud != null ? syncError(error) : 'Your saved activities could not be opened. They have not been overwritten. Please retry.';
      });
    }
  }

  Future<bool> commit(List<Entry> updated, {String? name}) async {
    if (saving || loading || loadError != null) return false;
    if (widget.cloud != null) {
      final before = SavedActivity(
        name: babyName,
        entries: entries.map((e) => e.copy()).toList(),
      );
      final after = SavedActivity(
        name: name ?? babyName,
        entries: updated.map((e) => e.copy()).toList(),
      );
      setState(() => saving = true);
      ++refreshGeneration;
      try {
        await widget.cloud!.save(before, after);
        return true;
      } catch (e) {
        if (mounted)
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Change was not saved'),
              content: Text(syncError(e)),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('OK'),
                ),
              ],
            ),
          );
        return false;
      } finally {
        if (mounted) {
          setState(() => saving = false);
          await refreshCloud();
        }
      }
    }
    final data = SavedActivity(
      name: name ?? babyName,
      entries: updated.map((e) => e.copy()).toList(),
    );
    // Block overlapping writes and only update the screen after disk success.
    setState(() => saving = true);
    try {
      while (mounted) {
        try {
          await storage.save(data);
          if (!mounted) return false;
          setState(() {
            entries
              ..clear()
              ..addAll(data.entries);
            babyName = data.name;
          });
          await syncLiveActivities();
          return true;
        } catch (error, stack) {
          debugPrint('Could not save activity data: $error\n$stack');
          if (!mounted) return false;
          final retry = await showDialog<bool>(
            context: context,
            barrierDismissible: false,
            builder: (ctx) => AlertDialog(
              title: const Text('Changes were not saved'),
              content: const Text(
                'The app could not save to this device. '
                'Your previously saved activities are unchanged. '
                'Free up storage if needed, then retry.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('Discard change'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Retry'),
                ),
              ],
            ),
          );
          if (retry != true) return false;
        }
      }
      return false;
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ticker?.cancel();
    recordsSubscription?.cancel();
    babySubscription?.cancel();
    ++refreshGeneration;
    super.dispose();
  }

  List<Entry> group(bool sleep) =>
      entries.where((e) => e.isSleep == sleep).toList()
        ..sort((a, b) => b.start.compareTo(a.start));
  Future<void> edit(Entry entry, {bool isNew = false}) async {
    if (loading || saving || loadError != null) return;
    // Advance this baseline after an in-place start so Save/Stop/Delete refer
    // to the committed record and revision, rather than the original draft.
    var baseline = entry.copy();
    var draft = isNew;

    Future<bool> persist(Object result, {Entry? finished}) async {
      if (!mounted || loading || saving || loadError != null) return false;
      if (!draft) {
        final current = entries.where((e) => e.id == baseline.id).toList();
        if (current.isEmpty ||
            jsonEncode(current.first.toJson()) !=
                jsonEncode(baseline.toJson())) {
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('This activity changed'),
              content: const Text(
                'Another device changed this record. Close and reopen the editor to use the latest version.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('OK'),
                ),
              ],
            ),
          );
          return false;
        }
      }
      final updated = List<Entry>.of(entries);
      if (result == 'delete') {
        updated.removeWhere((e) => e.id == baseline.id);
      } else if (result is Entry) {
        if (!draft) updated.removeWhere((e) => e.id == baseline.id);
        if (result.running &&
            updated.any((e) => e.running && e.isSleep == result.isSleep)) {
          await showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('A timer in this category is already running'),
              content: const Text(
                'Stop and save the active timer before starting another.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('OK'),
                ),
              ],
            ),
          );
          return false;
        }
        if (finished != null) updated.add(finished);
        updated.add(result);
      } else {
        return false;
      }
      final nextRevision = widget.cloud == null
          ? (finished == null ? baseline.revision : 0)
          : (draft || finished != null ? 1 : baseline.revision + 1);
      if (!await commit(updated)) return false;
      if (result is Entry) {
        // CloudStore increments this revision atomically. Do not adopt a newer
        // caregiver edit as our baseline if it arrives during the refresh.
        baseline = Entry.fromJson({
          ...result.toJson(),
          'revision': nextRevision,
        });
        draft = false;
      }
      return true;
    }

    final response = await showModalBottomSheet<Object>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: background,
      clipBehavior: Clip.antiAlias,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => EntryEditor(
        entry: entry.copy(),
        isNew: isNew,
        onSwitchSide: (finished, next) async {
          if (!await persist(next, finished: finished)) return null;
          return baseline.copy();
        },
        onStartTimer: (proposed) async {
          if (!await persist(proposed)) return null;
          return baseline.copy();
        },
        lastAmount: entries
            .where((e) => e.amount != null)
            .fold<Entry?>(
              null,
              (previous, e) =>
                  previous == null || e.start.isAfter(previous.start)
                  ? e
                  : previous,
            )
            ?.amount,
      ),
    );
    if (!mounted || response == null) return;
    await persist(response is TimerChange ? response.entry : response);
  }

  Future<void> chooseFeed() async {
    if (loading || saving || loadError != null) return;
    final kind = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: surface,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final kind in [
                'Breastfeed',
                'Bottle Feed',
                'Solids',
                'Combo Feed',
              ])
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 26,
                    vertical: 14,
                  ),
                  leading: Doodle(kind: kind, size: 60, color: yellow),
                  title: Text(kind, style: serif(27)),
                  onTap: () => Navigator.pop(ctx, kind),
                ),
            ],
          ),
        ),
      ),
    );
    if (kind != null && mounted) {
      final now = DateTime.now();
      await edit(Entry(kind: kind, start: now, end: now), isNew: true);
    }
  }

  Future<void> startSleep() async {
    if (loading || saving || loadError != null) return;
    final running = group(true).where((e) => e.running);
    if (running.isNotEmpty) {
      await edit(running.first);
      return;
    }
    final now = DateTime.now();
    await edit(Entry(kind: 'Sleep', start: now, end: now), isNew: true);
  }

  ButtonStyle get headerButtonStyle => IconButton.styleFrom(
    foregroundColor: Colors.white,
    backgroundColor: surface,
    side: const BorderSide(color: line),
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    minimumSize: const Size(44, 30),
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
    tapTargetSize: MaterialTapTargetSize.padded,
    iconSize: 21,
  );
  Future<void> rename() async {
    if (loading || saving || loadError != null) return;
    final originalName = babyName;
    final controller = TextEditingController(text: babyName);
    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Baby’s name'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 80,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (mounted &&
        value != null &&
        value.isNotEmpty &&
        babyName == originalName) {
      await commit(List<Entry>.of(entries), name: value);
    }
    // Dispose after the dialog route's exit animation.
    await Future<void>.delayed(const Duration(milliseconds: 350));
    controller.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (loading || loadError != null) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: loading
                  ? const CircularProgressIndicator()
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.folder_outlined, size: 42, color: ice),
                        const SizedBox(height: 18),
                        Text(loadError!, textAlign: TextAlign.center),
                        const SizedBox(height: 18),
                        OutlinedButton(
                          onPressed: loadSavedData,
                          child: const Text('Retry'),
                        ),
                        if (widget.cloud != null)
                          TextButton(
                            onPressed: () async {
                              await clearLiveActivities();
                              await FirebaseAuth.instance.signOut();
                            },
                            child: const Text('Sign out'),
                          ),
                      ],
                    ),
            ),
          ),
        ),
      );
    }
    return Stack(
      children: [
        AbsorbPointer(absorbing: saving, child: buildScaffold(context)),
        if (saving)
          const Positioned.fill(
            child: ColoredBox(
              color: Color(0x66000000),
              child: Center(child: CircularProgressIndicator()),
            ),
          ),
      ],
    );
  }

  Widget buildScaffold(BuildContext context) => Scaffold(
    body: SafeArea(
      bottom: false,
      child: tab == 0
          ? ListView(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 28),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 0, 32),
                  child: Row(
                    children: [
                      const CircleAvatar(
                        radius: 32,
                        backgroundColor: Colors.white,
                        child: Icon(Icons.child_care, color: blue, size: 48),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            InkWell(
                              onTap: rename,
                              child: Text(babyName, style: serif(25)),
                            ),
                            const SizedBox(height: 18),
                            Text(
                              dateText(DateTime.now()),
                              style: const TextStyle(fontSize: 14),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        style: headerButtonStyle,
                        tooltip: 'About your activities',
                        icon: const Icon(Icons.article_outlined),
                        onPressed: () => showDialog<void>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('Your activities'),
                            content: const Text(
                              'Use Account to share records with caregivers. Shared saves require internet; downloaded records are cached for offline reading. In local mode, records stay on this device. Tap Save to keep edits. Activity shows the last 48 hours; older records remain in Trends. Photo attachments, History and Guides are not connected yet.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(ctx),
                                child: const Text('OK'),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        style: headerButtonStyle,
                        tooltip: 'Edit baby’s name',
                        onPressed: rename,
                        icon: const Icon(Icons.more_horiz),
                      ),
                    ],
                  ),
                ),
                if (liveNotice != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          liveNotice!,
                          style: const TextStyle(color: ice, fontSize: 13),
                        ),
                        TextButton(
                          onPressed: syncLiveActivities,
                          child: const Text('Retry Live Activities'),
                        ),
                      ],
                    ),
                  ),
                if (widget.cloud != null) ...[
                  Text(
                    cloudNotice ?? 'Shared baby · changes require internet',
                    style: const TextStyle(fontSize: 12, color: ice),
                  ),
                  TextButton(
                    onPressed: refreshCloud,
                    child: const Text('Refresh shared records'),
                  ),
                ],
                activityCard(false),
                const SizedBox(height: 24),
                activityCard(true),
              ],
            )
          : tab == 2
          ? TrendsPage(entries: entries)
          : tab == 4
          ? CloudAccount(store: widget.cloud, onSignIn: widget.onSignIn)
          : Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(tabs[tab], style: serif(36)),
                    const SizedBox(height: 16),
                    const Text(
                      'This tab is ready for the next design.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    OutlinedButton(
                      onPressed: () => setState(() => tab = 0),
                      child: const Text('Back to Activity'),
                    ),
                  ],
                ),
              ),
            ),
    ),
    bottomNavigationBar: DecoratedBox(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: line)),
      ),
      child: BottomNavigationBar(
        currentIndex: tab,
        onTap: (i) => setState(() => tab = i),
        type: BottomNavigationBarType.fixed,
        backgroundColor: surface,
        selectedItemColor: blue,
        unselectedItemColor: const Color(0xFF868C92),
        selectedFontSize: 11,
        unselectedFontSize: 11,
        iconSize: 29,
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.wb_sunny_outlined),
            label: 'Activity',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.calendar_today_outlined),
            label: 'History',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.trending_up),
            label: 'Trends',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.menu_book_outlined),
            label: 'Guides',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.favorite_outline),
            label: 'Account',
          ),
        ],
      ),
    ),
  );
  Widget activityCard(bool sleep) {
    final list = group(sleep);
    final active = list.where((e) => e.running);
    final cutoff = DateTime.now().subtract(const Duration(hours: 48));
    final recent = list
        .where((e) => e.running || !(e.end ?? e.start).isBefore(cutoff))
        .toList();
    final latest = list.isEmpty ? null : list.first;
    final running = active.isNotEmpty;
    final accent = sleep ? ice : yellow;
    final expanded = sleep ? sleepExpanded : feedExpanded;
    final breastfeeds = list.where(
      (e) => e.kind == 'Breastfeed' || e.kind == 'Combo Feed',
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: ColoredBox(
        color: surface,
        child: Column(
          children: [
            Stack(
              children: [
                Column(
                  children: [
                    Container(
                      height: 50,
                      color: accent,
                      alignment: Alignment.centerLeft,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Text(
                        sleep ? 'Sleep' : 'Feed',
                        style: serif(30, background),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 34, 16, 28),
                      child: Row(
                        children: [
                          Doodle(
                            kind: sleep ? 'Sleep' : 'Breastfeed',
                            size: 66,
                            color: accent,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  sleep
                                      ? (running ? 'Sleeping' : 'Last sleep')
                                      : (running ? 'Feeding' : 'Last feeding'),
                                  style: serif(23),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  latest == null
                                      ? 'No entries yet'
                                      : running
                                      ? durationText(active.first.duration)
                                      : timeAgo(
                                          DateTime.now().difference(
                                            latest.end ?? latest.start,
                                          ),
                                        ),
                                  style: const TextStyle(fontSize: 16),
                                ),
                              ],
                            ),
                          ),
                          if (!sleep && breastfeeds.isNotEmpty)
                            Column(
                              children: [
                                Text(breastfeeds.first.side, style: serif(43)),
                                const SizedBox(height: 6),
                                Text('last side', style: serif(16)),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                Positioned(
                  top: 24,
                  right: 16,
                  child: IconButton.filled(
                    tooltip: sleep
                        ? (running ? 'Open sleep timer' : 'Start sleep timer')
                        : 'Add feeding',
                    style: IconButton.styleFrom(
                      backgroundColor: running ? orange : blue,
                      foregroundColor: Colors.white,
                      fixedSize: const Size(48, 48),
                    ),
                    onPressed: sleep ? startSleep : chooseFeed,
                    icon: Icon(
                      sleep && running ? Icons.timer_outlined : Icons.add,
                      size: 29,
                    ),
                  ),
                ),
              ],
            ),
            const Divider(height: 1),
            InkWell(
              onTap: () => setState(() {
                if (sleep) {
                  sleepExpanded = !sleepExpanded;
                } else {
                  feedExpanded = !feedExpanded;
                }
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 15,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        expanded ? 'Show Less' : 'Show More',
                        style: const TextStyle(fontSize: 15, height: 1.2),
                      ),
                    ),
                    Icon(
                      expanded
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                      size: 22,
                    ),
                  ],
                ),
              ),
            ),
            if (expanded) ...[
              const Padding(
                padding: EdgeInsets.all(10),
                child: Text(
                  'Last 48 hours',
                  style: TextStyle(fontSize: 12, color: Colors.white70),
                ),
              ),
              if (recent.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(20),
                  child: Text(
                    'No entries in the last 48 hours. Tap + to add one.',
                  ),
                ),
              for (final e in recent) ...[
                const Divider(height: 1),
                InkWell(
                  onTap: () => edit(e),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 11,
                    ),
                    child: Row(
                      children: [
                        if (!sleep) ...[
                          Doodle(kind: e.kind, size: 32, color: accent),
                          const SizedBox(width: 14),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                sleep
                                    ? '${entryTime(e.start)}${e.end == null ? '  Timer running' : '–${entryTime(e.end!)}'}'
                                    : entryTime(e.start),
                                style: const TextStyle(
                                  fontSize: 16,
                                  height: 1.2,
                                ),
                              ),
                              if (e.end != null || !sleep) ...[
                                const SizedBox(height: 5),
                                Row(
                                  children: [
                                    Flexible(
                                      child: Container(
                                        width:
                                            ((e.amount != null
                                                    ? e.amount! * 16
                                                    : e.duration.inSeconds /
                                                          60 *
                                                          (sleep ? 0.55 : 9.0)))
                                                .clamp(20.0, 150.0)
                                                .toDouble(),
                                        height: 6,
                                        decoration: BoxDecoration(
                                          color: accent,
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      e.amount != null
                                          ? '${e.amount == e.amount!.roundToDouble() ? e.amount!.toInt() : e.amount} fl oz'
                                          : e.kind == 'Solids'
                                          ? 'Solids'
                                          : e.kind == 'Bottle Feed'
                                          ? 'Amount not entered'
                                          : durationText(e.duration),
                                      style: const TextStyle(
                                        fontSize: 14,
                                        height: 1.2,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                        const Icon(Icons.chevron_right, size: 23),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class TimerChange {
  TimerChange(this.entry);
  final Entry entry;
}

class EntryEditor extends StatefulWidget {
  const EntryEditor({
    super.key,
    required this.entry,
    required this.isNew,
    required this.onStartTimer,
    required this.onSwitchSide,
    this.lastAmount,
  });
  final Entry entry;
  final bool isNew;
  final Future<Entry?> Function(Entry entry) onStartTimer;
  final Future<Entry?> Function(Entry finished, Entry next) onSwitchSide;
  final double? lastAmount;
  @override
  State<EntryEditor> createState() => _EntryEditorState();
}

class _EntryEditorState extends State<EntryEditor> {
  late Entry e;
  late bool isNew;
  bool starting = false;
  late final TextEditingController notes;
  late final TextEditingController amount;
  Timer? ticker;
  String? error;
  bool startWasEdited = false;
  bool get bottle => e.kind == 'Bottle Feed' || e.kind == 'Combo Feed';
  bool get breast => e.kind == 'Breastfeed' || e.kind == 'Combo Feed';
  @override
  void initState() {
    super.initState();
    e = widget.entry.copy();
    isNew = widget.isNew;
    if (!e.timed) e.end = e.start;
    notes = TextEditingController(text: e.notes);
    amount = TextEditingController(text: e.amount?.toString() ?? '');
    ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    ticker?.cancel();
    notes.dispose();
    amount.dispose();
    super.dispose();
  }

  Future<void> editDuration() async {
    final d = e.duration.isNegative ? Duration.zero : e.duration;
    final hours = TextEditingController(text: '${d.inHours}');
    final minutes = TextEditingController(text: '${d.inMinutes % 60}');
    final seconds = TextEditingController(text: '${d.inSeconds % 60}');
    String? message;
    final result = await showDialog<Duration>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('Edit total time'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'A running timer keeps counting from the adjusted start time.',
              ),
              Row(
                children: [
                  for (final item in [
                    (hours, 'Hours'),
                    (minutes, 'Minutes'),
                    (seconds, 'Seconds'),
                  ])
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: TextField(
                          controller: item.$1,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          decoration: InputDecoration(labelText: item.$2),
                        ),
                      ),
                    ),
                ],
              ),
              if (message != null)
                Text(message!, style: const TextStyle(color: orange)),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () {
                final h = int.tryParse(hours.text);
                final m = int.tryParse(minutes.text);
                final sec = int.tryParse(seconds.text);
                if (h == null ||
                    m == null ||
                    sec == null ||
                    h > 10000 ||
                    m > 59 ||
                    sec > 59) {
                  update(
                    () =>
                        message = 'Enter hours, and minutes/seconds from 0–59.',
                  );
                  return;
                }
                Navigator.pop(
                  ctx,
                  Duration(hours: h, minutes: m, seconds: sec),
                );
              },
              child: const Text('Done'),
            ),
          ],
        ),
      ),
    );
    if (mounted && result != null)
      setState(() {
        e.setDuration(result);
        startWasEdited = true;
        error = null;
      });
    // Controllers belong to the dialog route until its exit animation completes.
    await Future<void>.delayed(const Duration(milliseconds: 350));
    hours.dispose();
    minutes.dispose();
    seconds.dispose();
  }

  Future<void> pickTime(bool start) async {
    var value = start ? e.start : e.end ?? DateTime.now();
    final date = TextEditingController(
      text:
          '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}',
    );
    final time = TextEditingController(text: clock(value));
    var typing = false;
    String? message;
    final result = await showModalBottomSheet<DateTime>(
      context: context,
      backgroundColor: surface,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => SafeArea(
          child: Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.of(ctx).viewInsets.bottom,
            ),
            child: SizedBox(
              height: 340,
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Cancel'),
                      ),
                      TextButton(
                        onPressed: () => update(() {
                          typing = !typing;
                          message = null;
                          date.text =
                              '${value.year}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
                          time.text = clock(value);
                        }),
                        child: Text(
                          typing ? 'Use scroll picker' : 'Type date / time',
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          if (typing) {
                            final parsed = parseEnteredTime(
                              date.text,
                              time.text,
                            );
                            if (parsed == null) {
                              update(
                                () => message =
                                    'Use YYYY-MM-DD and HH:MM (24-hour time).',
                              );
                              return;
                            }
                            value = parsed;
                          }
                          if (value.isAfter(DateTime.now())) {
                            update(
                              () => message =
                                  'Choose a time that is not in the future.',
                            );
                            return;
                          }
                          Navigator.pop(ctx, value);
                        },
                        child: const Text('Done'),
                      ),
                    ],
                  ),
                  if (message != null)
                    Text(message!, style: const TextStyle(color: orange)),
                  Expanded(
                    child: typing
                        ? Padding(
                            padding: const EdgeInsets.all(20),
                            child: Column(
                              children: [
                                TextField(
                                  controller: date,
                                  keyboardType: TextInputType.datetime,
                                  decoration: const InputDecoration(
                                    labelText: 'Date · YYYY-MM-DD',
                                  ),
                                ),
                                TextField(
                                  controller: time,
                                  keyboardType: TextInputType.datetime,
                                  decoration: const InputDecoration(
                                    labelText: 'Time · HH:MM',
                                    helperText:
                                        '24-hour time, for example 21:30',
                                  ),
                                ),
                              ],
                            ),
                          )
                        : CupertinoTheme(
                            data: const CupertinoThemeData(
                              brightness: Brightness.dark,
                            ),
                            child: CupertinoDatePicker(
                              initialDateTime: value,
                              use24hFormat: true,
                              mode: CupertinoDatePickerMode.dateAndTime,
                              onDateTimeChanged: (d) => value = d,
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (result != null && mounted)
      setState(() {
        if (start) {
          final wasZero = e.end == e.start;
          e.start = result;
          startWasEdited = true;
          if (!e.timed || (isNew && wasZero)) e.end = result;
        } else {
          e.end = result;
        }
        error = null;
      });
    await Future<void>.delayed(const Duration(milliseconds: 350));
    date.dispose();
    time.dispose();
  }

  void selectSide(String side) {
    if (starting || side == e.side) return;
    if (e.running) {
      save(timerChange: true, nextSide: side);
    } else {
      setState(() => e.side = side);
    }
  }

  Future<void> save({bool timerChange = false, String? nextSide}) async {
    if (starting) return;
    error = null;
    if (!e.timed) e.end = e.start;
    if (isNew && e.timed && e.end != null && !e.end!.isAfter(e.start)) {
      setState(
        () => error = 'Tap Start Timer, or enter a duration to save a completed activity.',
      );
      return;
    }
    if (e.start.isAfter(DateTime.now())) {
      setState(() => error = 'Start time cannot be in the future.');
      return;
    }
    if (e.end != null && e.end!.isAfter(DateTime.now())) {
      setState(() => error = 'End time cannot be in the future.');
      return;
    }
    if (e.end != null && e.end!.isBefore(e.start)) {
      setState(() => error = 'End time must be after start time.');
      return;
    }
    if (bottle) {
      final value = double.tryParse(amount.text.trim());
      if (amount.text.trim().isEmpty) {
        // A running/completed bottle can be saved before its amount is known.
        e.amount = null;
      } else if (value == null || !value.isFinite || value <= 0) {
        setState(() => error = 'Enter an amount greater than zero.');
        return;
      }
      e.amount = value;
    }
    e.notes = notes.text.trim();
    if (timerChange && e.running) {
      setState(() => starting = true);
      try {
        final Entry? saved;
        if (nextSide == null) {
          saved = await widget.onStartTimer(e.copy());
        } else {
          final now = DateTime.now();
          saved = await widget.onSwitchSide(
            e.copy()..end = now,
            Entry(kind: e.kind, start: now, side: nextSide, milk: e.milk),
          );
        }
        if (!mounted) return;
        if (saved == null) {
          setState(
            () => error = 'The timer was not started. Resolve the save issue and try again.',
          );
          return;
        }
        final active = saved.copy();
        setState(() {
          if (nextSide != null) {
            notes.clear();
            amount.clear();
          }
          e = active;
          isNew = false;
          startWasEdited = false;
        });
      } catch (_) {
        if (mounted)
          setState(
            () => error = 'Could not start the timer. Please try again.',
          );
      } finally {
        if (mounted) setState(() => starting = false);
      }
      return;
    }
    Navigator.pop(context, timerChange ? TimerChange(e) : e);
  }

  Future<void> remove() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this activity?'),
        content: const Text(
          'Delete this activity? For a shared baby, the deletion will sync to all caregivers.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete', style: TextStyle(color: orange)),
          ),
        ],
      ),
    );
    if (mounted && yes == true) Navigator.pop(context, 'delete');
  }

  Widget field(String title, Widget trailing, {VoidCallback? onTap}) => Column(
    children: [
      const Divider(height: 1),
      InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 21),
          child: Row(
            children: [
              Text(title, style: serif(23)),
              const SizedBox(width: 18),
              Expanded(
                child: Align(alignment: Alignment.centerRight, child: trailing),
              ),
            ],
          ),
        ),
      ),
    ],
  );
  Widget choice(String label, bool selected, VoidCallback onTap) => Semantics(
    selected: selected,
    child: InkWell(
      borderRadius: BorderRadius.circular(50),
      onTap: onTap,
      child: Container(
        width: 82,
        height: 82,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: selected ? blue : Colors.transparent,
          border: Border.all(color: blue),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 18,
            color: selected ? Colors.white : blue,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final d = e.duration.isNegative ? Duration.zero : e.duration;
    return PopScope(
      canPop: !starting,
      child: AbsorbPointer(
        absorbing: starting,
        child: SizedBox(
          height: MediaQuery.of(context).size.height * .81,
          child: Column(
            children: [
              Container(
                color: e.isSleep ? ice : yellow,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: 'Cancel',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(
                        Icons.close,
                        color: background,
                        size: 28,
                      ),
                    ),
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(e.kind, style: serif(34, background)),
                      ),
                    ),
                    TextButton(
                      onPressed: () => save(),
                      child: const Text(
                        'Save',
                        style: TextStyle(color: background, fontSize: 17),
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.of(context).viewInsets.bottom + 24,
                  ),
                  child: Column(
                    children: [
                      ColoredBox(
                        color: surface,
                        child: Column(
                          children: [
                            if (e.timed)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  18,
                                  18,
                                  18,
                                  36,
                                ),
                                child: Column(
                                  children: [
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        const Icon(
                                          Icons.auto_awesome,
                                          size: 36,
                                        ),
                                        Text('Total Time', style: serif(24)),
                                        const Icon(
                                          Icons.star_outline,
                                          size: 38,
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 12),
                                    InkWell(
                                      onTap: editDuration,
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          '${d.inHours}ʰ ${d.inMinutes.remainder(60).toString().padLeft(2, '0')}ᵐ ${d.inSeconds.remainder(60).toString().padLeft(2, '0')}ˢ',
                                          style: const TextStyle(
                                            fontSize: 58,
                                            fontWeight: FontWeight.w200,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    const Text(
                                      'Tap the time to edit. Start and Stop save immediately.',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.white70,
                                      ),
                                    ),
                                    const SizedBox(height: 18),
                                    FilledButton(
                                      style: FilledButton.styleFrom(
                                        backgroundColor: orange,
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 24,
                                          vertical: 14,
                                        ),
                                      ),
                                      onPressed: starting
                                          ? null
                                          : () async {
                                              final previous = e.copy();
                                              if (e.running) {
                                                e.end = DateTime.now();
                                              } else if (e.isSleep && !isNew) {
                                                e.resumeSleep(DateTime.now());
                                              } else {
                                                if (!(isNew &&
                                                    startWasEdited)) {
                                                  e.start = DateTime.now()
                                                      .subtract(d);
                                                }
                                                e.end = null;
                                              }
                                              await save(timerChange: true);
                                              if (!mounted) return;
                                              // A validation error leaves the editor open.
                                              if (error != null)
                                                setState(() {
                                                  e = previous;
                                                });
                                            },
                                      child: Text(
                                        starting
                                            ? 'Starting…'
                                            : e.end == null
                                            ? 'Stop Timer'
                                            : (isNew
                                                  ? 'Start Timer'
                                                  : 'Resume Timer'),
                                        style: const TextStyle(fontSize: 18),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            if (bottle)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 40,
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    choice(
                                      'breast\nmilk',
                                      e.milk == 'breast milk',
                                      () => setState(
                                        () => e.milk = 'breast milk',
                                      ),
                                    ),
                                    const SizedBox(width: 20),
                                    choice(
                                      'formula',
                                      e.milk == 'formula',
                                      () => setState(() => e.milk = 'formula'),
                                    ),
                                  ],
                                ),
                              ),
                            if (breast)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 24,
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    choice(
                                      'left',
                                      e.side == 'left',
                                      () => selectSide('left'),
                                    ),
                                    const SizedBox(width: 20),
                                    choice(
                                      'right',
                                      e.side == 'right',
                                      () => selectSide('right'),
                                    ),
                                  ],
                                ),
                              ),
                            if (e.kind == 'Solids')
                              const Padding(
                                padding: EdgeInsets.all(30),
                                child: Doodle(
                                  kind: 'Solids',
                                  size: 70,
                                  color: yellow,
                                ),
                              ),
                            field(
                              'Start Time',
                              Text(
                                timestamp(e.start),
                                textAlign: TextAlign.right,
                              ),
                              onTap: () => pickTime(true),
                            ),
                            if (e.timed)
                              field(
                                'End Time',
                                Text(
                                  e.end == null ? 'Add' : timestamp(e.end!),
                                  textAlign: TextAlign.right,
                                ),
                                onTap: () => pickTime(false),
                              ),
                            if (bottle) ...[
                              field(
                                'Amount',
                                SizedBox(
                                  width: 145,
                                  child: TextField(
                                    controller: amount,
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                          decimal: true,
                                        ),
                                    textAlign: TextAlign.right,
                                    decoration: const InputDecoration(
                                      hintText: 'Add',
                                      suffixText: ' fl oz',
                                      border: InputBorder.none,
                                    ),
                                  ),
                                ),
                              ),
                              if (widget.lastAmount != null)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    0,
                                    16,
                                    12,
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          'Use last amount: ${widget.lastAmount} fl oz?',
                                          style: const TextStyle(fontSize: 14),
                                        ),
                                      ),
                                      OutlinedButton(
                                        onPressed: () => setState(
                                          () => amount.text = widget.lastAmount
                                              .toString(),
                                        ),
                                        child: const Text('Yes'),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                            const Divider(height: 1),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 12,
                              ),
                              child: TextField(
                                controller: notes,
                                minLines: 1,
                                maxLines: 5,
                                decoration: InputDecoration(
                                  hintText: e.kind == 'Solids'
                                      ? 'Notes / foods offered'
                                      : 'Notes',
                                  hintStyle: serif(23),
                                  border: InputBorder.none,
                                ),
                              ),
                            ),
                            const Divider(height: 1),
                          ],
                        ),
                      ),
                      if (error != null)
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(
                            error!,
                            style: const TextStyle(color: orange),
                          ),
                        ),
                      const SizedBox(height: 16),
                      const OutlinedButton(
                        onPressed: null,
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 10,
                          ),
                          child: Text('Add Photo'),
                        ),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Photo attachments coming later',
                        style: TextStyle(fontSize: 12, color: Colors.white54),
                      ),
                      if (!isNew) ...[
                        const SizedBox(height: 30),
                        const Text('Saved locally on this device'),
                        const SizedBox(height: 12),
                        TextButton(
                          onPressed: remove,
                          child: const Text(
                            'Delete',
                            style: TextStyle(color: orange, fontSize: 18),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// Original vector doodles: scale cleanly without assets or packages.
class Doodle extends StatelessWidget {
  const Doodle({
    super.key,
    required this.kind,
    required this.size,
    required this.color,
  });
  final String kind;
  final double size;
  final Color color;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _DoodlePainter(kind, color)),
    ),
  );
}

class _DoodlePainter extends CustomPainter {
  _DoodlePainter(this.kind, this.color);
  final String kind;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 80, size.height / 80);
    final fill = Paint()..color = color;
    final stroke = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(
      Path()
        ..moveTo(18, 25)
        ..cubicTo(37, 5, 49, 28, 62, 31)
        ..cubicTo(84, 42, 67, 74, 45, 75)
        ..cubicTo(12, 78, 0, 53, 18, 25),
      fill,
    );
    if (kind == 'Sleep') {
      canvas.drawPath(
        Path()
          ..moveTo(48, 5)
          ..cubicTo(1, 14, 2, 61, 36, 68)
          ..quadraticBezierTo(55, 73, 69, 61)
          ..cubicTo(23, 60, 22, 25, 48, 5),
        stroke,
      );
      final star = Path();
      for (var i = 0; i < 10; i++) {
        final angle = -math.pi / 2 + i * math.pi / 5;
        final radius = i.isEven ? 12.0 : 5.0;
        final x = 61 + math.cos(angle) * radius,
            y = 27 + math.sin(angle) * radius;
        if (i == 0) {
          star.moveTo(x, y);
        } else {
          star.lineTo(x, y);
        }
      }
      canvas.drawPath(star..close(), stroke);
    } else if (kind == 'Bottle Feed' || kind == 'Combo Feed') {
      canvas.save();
      canvas.translate(40, 40);
      canvas.rotate(-.4);
      canvas.translate(-40, -40);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(24, 29, 32, 40),
          const Radius.circular(4),
        ),
        stroke,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(23, 21, 34, 8),
          const Radius.circular(2),
        ),
        stroke,
      );
      canvas.drawPath(
        Path()
          ..moveTo(29, 21)
          ..lineTo(30, 15)
          ..lineTo(35, 12)
          ..cubicTo(29, -1, 49, -1, 44, 12)
          ..lineTo(50, 16)
          ..lineTo(51, 21),
        stroke,
      );
      canvas.drawLine(const Offset(43, 39), const Offset(52, 39), stroke);
      canvas.drawLine(const Offset(46, 47), const Offset(52, 47), stroke);
      canvas.restore();
    } else if (kind == 'Solids') {
      canvas.save();
      canvas.rotate(-.35);
      canvas.drawOval(const Rect.fromLTWH(9, 16, 22, 30), stroke);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          const Rect.fromLTWH(16, 47, 8, 36),
          const Radius.circular(5),
        ),
        stroke,
      );
      canvas.restore();
    } else {
      canvas.drawPath(
        Path()
          ..moveTo(13, 16)
          ..cubicTo(-7, 52, 23, 80, 54, 65)
          ..quadraticBezierTo(81, 53, 71, 27),
        stroke,
      );
      canvas.drawOval(const Rect.fromLTWH(31, 40, 9, 8), stroke);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _DoodlePainter oldDelegate) =>
      kind != oldDelegate.kind || color != oldDelegate.color;
}
