part of 'main.dart';

String newRecordId() => base64UrlEncode(
  List<int>.generate(24, (_) => math.Random.secure().nextInt(256)),
).replaceAll('=', '');

String syncError(Object error) {
  if (error is FirebaseException) {
    if (error.code == 'permission-denied') {
      return 'Access denied. Check the published Firestore rules and your caregiver access.';
    }
    if (error.code == 'unavailable' || error.code == 'deadline-exceeded') {
      return 'Connect to the internet and try again. Your existing records are unchanged.';
    }
    return error.message ?? error.code;
  }
  return error.toString().replaceFirst('Bad state: ', '');
}

Future<void> clearLiveActivities() async {
  if (!Platform.isIOS) return;
  try {
    await const MethodChannel('mateo/live_activities')
        .invokeMethod<void>('disableRemote');
  } on MissingPluginException {
    // The original bridge has no remote push registration.
  }
  try {
    await const MethodChannel('mateo/live_activities')
        .invokeMethod<void>('sync', {'name': '', 'timers': <Object>[]});
  } catch (_) {}
}

class CloudStore {
  CloudStore(this.babyId, this.uid);
  final String babyId, uid;
  final db = FirebaseFirestore.instance;
  DocumentReference<Map<String, dynamic>> get baby =>
      db.collection('babies').doc(babyId);
  CollectionReference<Map<String, dynamic>> get records =>
      baby.collection('entries');

  Future<SavedActivity> load() async {
    final results = await Future.wait([baby.get(), records.get()]);
    final parent = results[0] as DocumentSnapshot<Map<String, dynamic>>;
    final list = results[1] as QuerySnapshot<Map<String, dynamic>>;
    if (!parent.exists)
      throw StateError('This shared baby profile is unavailable.');
    return SavedActivity(
      name: parent.data()!['name'] as String,
      entries: list.docs.where((d) => d.data()['deleted'] != true).map((d) {
        final value = Map<String, dynamic>.from(d.data()['data'] as Map);
        value['id'] = d.id;
        value['revision'] = d.data()['revision'];
        return Entry.fromJson(value);
      }).toList(),
    );
  }

  // A transaction checks each changed record and the active timer slots.
  // Unrelated records from another caregiver are never overwritten.
  Future<void> save(SavedActivity before, SavedActivity after) async {
    final old = {for (final e in before.entries) e.id: e};
    final next = {for (final e in after.entries) e.id: e};
    final changed = {...old.keys, ...next.keys}
        .where(
          (id) =>
              jsonEncode(old[id]?.toJson()) != jsonEncode(next[id]?.toJson()),
        )
        .toList();
    if (changed.length > 20)
      throw StateError('Save smaller groups of changes.');
    await db.runTransaction((tx) async {
      final parent = await tx.get(baby);
      final meta = parent.data();
      if (meta == null) throw StateError('Baby profile is unavailable.');
      final snapshots = <String, DocumentSnapshot<Map<String, dynamic>>>{};
      for (final id in changed) {
        snapshots[id] = await tx.get(records.doc(id));
      }
      String? sleep = meta['runningSleep'] as String?;
      String? feed = meta['runningFeed'] as String?;
      // Clear a legacy bottle timer slot without deleting its record.
      if (feed != null) {
        final oldFeed = await tx.get(records.doc(feed));
        if (oldFeed.data()?['data']?['kind'] == 'Bottle Feed') feed = null;
      }
      for (final id in changed) {
        final existing = snapshots[id]!.data();
        if (old[id] == null
            ? existing != null
            : existing == null ||
                  existing['deleted'] == true ||
                  existing['revision'] != old[id]!.revision) {
          throw StateError(
            'Another caregiver changed this record. Close the editor, refresh, and try again.',
          );
        }
        if (sleep == id) sleep = null;
        if (feed == id) feed = null;
      }
      for (final id in changed) {
        final e = next[id];
        if (e != null && e.running) {
          if ((e.isSleep ? sleep : feed) != null) {
            throw StateError(
              'Another timer in this category is running. Refresh to see it.',
            );
          }
          if (e.isSleep) {
            sleep = id;
          } else {
            feed = id;
          }
        }
      }
      if (before.name != after.name && meta['name'] != before.name) {
        throw StateError(
          'The baby name changed on another device. Refresh and try again.',
        );
      }
      tx.update(baby, {
        if (before.name != after.name) 'name': after.name,
        'runningSleep': sleep,
        'runningFeed': feed,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      for (final id in changed) {
        final e = next[id];
        tx.set(records.doc(id), {
          'data': (e ?? old[id]!).toJson()..remove('revision'),
          'deleted': e == null,
          'revision': (snapshots[id]!.data()?['revision'] as int? ?? 0) + 1,
          'updatedBy': uid,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
    });
  }

  Future<int> importLocal() async {
    final storage = ActivityStorage();
    final local = await storage.load();
    // Persist new IDs before uploading, so retries retain the same identities.
    await storage.save(local);
    int count = 0;
    for (final e in local.entries) {
      final exists = await records
          .doc(e.id)
          .get(const GetOptions(source: Source.server));
      // Tombstones are retained so importing again cannot resurrect deletions.
      if (exists.exists) continue;
      final current = await load();
      await save(
        current,
        SavedActivity(name: current.name, entries: [...current.entries, e]),
      );
      count++;
    }
    return count;
  }

  Future<String> invite() async {
    final code = newRecordId();
    await baby.collection('invites').doc(code).set({
      'createdBy': uid,
      'createdAt': FieldValue.serverTimestamp(),
      'expiresAt': Timestamp.fromDate(
        DateTime.now().add(const Duration(days: 7)),
      ),
      'usedBy': null,
    });
    return '$babyId.$code';
  }
}

class SyncGate extends StatefulWidget {
  const SyncGate({super.key});
  @override
  State<SyncGate> createState() => _SyncGateState();
}

class _SyncGateState extends State<SyncGate> {
  bool local = false;
  late final Stream<User?> auth = FirebaseAuth.instance.authStateChanges();
  @override
  Widget build(BuildContext context) {
    if (local)
      return ActivityPage(
        onSignIn: () async {
          await clearLiveActivities();
          if (mounted) setState(() => local = false);
        },
      );
    return StreamBuilder<User?>(
      stream: auth,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting)
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        final user = snapshot.data;
        if (user == null)
          return SignInPage(onLocal: () => setState(() => local = true));
        return FamilyGate(key: ValueKey(user.uid), user: user);
      },
    );
  }
}

class FamilyGate extends StatefulWidget {
  const FamilyGate({super.key, required this.user});
  final User user;
  @override
  State<FamilyGate> createState() => _FamilyGateState();
}

class _FamilyGateState extends State<FamilyGate> {
  late final profile = FirebaseFirestore.instance
      .collection('users')
      .doc(widget.user.uid)
      .snapshots();
  @override
  Widget build(BuildContext context) =>
      StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
        stream: profile,
        builder: (context, snapshot) {
          if (snapshot.hasError)
            return Scaffold(
              body: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      Text(syncError(snapshot.error!)),
                      TextButton(
                        onPressed: () => FirebaseAuth.instance.signOut(),
                        child: const Text('Sign out'),
                      ),
                    ],
                  ),
                ),
              ),
            );
          if (!snapshot.hasData)
            return const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            );
          final id = snapshot.data!.data()?['babyId'] as String?;
          if (id == null) return FamilySetup(user: widget.user);
          return ActivityPage(
            key: ValueKey('${widget.user.uid}/$id'),
            cloud: CloudStore(id, widget.user.uid),
          );
        },
      );
}

class SignInPage extends StatefulWidget {
  const SignInPage({super.key, required this.onLocal});
  final VoidCallback onLocal;
  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  final email = TextEditingController(), password = TextEditingController();
  bool register = false, busy = false;
  String? message;
  Future<void> submit({bool reset = false}) async {
    if (email.text.trim().isEmpty || (!reset && password.text.isEmpty)) {
      setState(() => message = 'Enter your email and password.');
      return;
    }
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final auth = FirebaseAuth.instance;
      if (reset) {
        await auth.sendPasswordResetEmail(email: email.text.trim());
        if (mounted)
          setState(
            () => message = 'Check your email for password reset instructions.',
          );
      } else if (register) {
        await auth.createUserWithEmailAndPassword(
          email: email.text.trim(),
          password: password.text,
        );
      } else {
        await auth.signInWithEmailAndPassword(
          email: email.text.trim(),
          password: password.text,
        );
      }
    } catch (e) {
      if (mounted) setState(() => message = syncError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    email.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Mateo', style: serif(44)),
                const SizedBox(height: 12),
                const Text('Keep everyone caring for your baby up to date.'),
                const SizedBox(height: 28),
                TextField(
                  controller: email,
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  decoration: const InputDecoration(labelText: 'Email'),
                ),
                TextField(
                  controller: password,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Password'),
                ),
                const SizedBox(height: 20),
                if (message != null) Text(message!),
                FilledButton(
                  onPressed: busy ? null : submit,
                  child: Text(register ? 'Create account' : 'Sign in'),
                ),
                TextButton(
                  onPressed: busy
                      ? null
                      : () => setState(() => register = !register),
                  child: Text(
                    register
                        ? 'Already have an account? Sign in'
                        : 'Create a caregiver account',
                  ),
                ),
                TextButton(
                  onPressed: busy ? null : () => submit(reset: true),
                  child: const Text('Forgot password?'),
                ),
                TextButton(
                  onPressed: busy ? null : widget.onLocal,
                  child: const Text('Use only on this device'),
                ),
                if (busy) const Center(child: CircularProgressIndicator()),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class FamilySetup extends StatefulWidget {
  const FamilySetup({super.key, required this.user});
  final User user;
  @override
  State<FamilySetup> createState() => _FamilySetupState();
}

class _FamilySetupState extends State<FamilySetup> {
  final name = TextEditingController(text: 'Mateo'),
      code = TextEditingController();
  bool busy = false, import = true;
  String? message;
  Future<void> perform(bool joining) async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final db = FirebaseFirestore.instance;
      final uid = widget.user.uid;
      final profile = db.collection('users').doc(uid);
      if (joining) {
        final parts = code.text.trim().split('.');
        if (parts.length != 2 ||
            parts.any((v) => !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(v)))
          throw StateError('Paste the complete invitation code.');
        final baby = db.collection('babies').doc(parts[0]);
        final invite = baby.collection('invites').doc(parts[1]);
        await db.runTransaction((tx) async {
          final data = (await tx.get(invite)).data();
          if (data == null ||
              data['usedBy'] != null ||
              (data['expiresAt'] as Timestamp).toDate().isBefore(
                DateTime.now(),
              ))
            throw StateError(
              'This invitation has expired or was already used.',
            );
          tx.set(baby.collection('members').doc(uid), {
            'inviteCode': parts[1],
            'joinedAt': FieldValue.serverTimestamp(),
          });
          tx.update(invite, {'usedBy': uid});
          tx.set(profile, {'babyId': parts[0]});
        });
      } else {
        if (name.text.trim().isEmpty)
          throw StateError('Enter your baby’s name.');
        final baby = db.collection('babies').doc(uid);
        await db.runTransaction((tx) async {
          final existing = await tx.get(baby);
          if (!existing.exists) {
            tx.set(baby, {
              'name': name.text.trim(),
              'ownerId': uid,
              'runningSleep': null,
              'runningFeed': null,
              'updatedAt': FieldValue.serverTimestamp(),
            });
            tx.set(baby.collection('members').doc(uid), {
              'inviteCode': '',
              'joinedAt': FieldValue.serverTimestamp(),
            });
          }
        });
        if (import) await CloudStore(uid, uid).importLocal();
        // Link only after import; an interrupted import can be resumed safely.
        await profile.set({'babyId': uid});
      }
    } catch (e) {
      if (mounted) setState(() => message = syncError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  void dispose() {
    name.dispose();
    code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(26),
        children: [
          Text('Your baby', style: serif(36)),
          const SizedBox(height: 12),
          Text(widget.user.email ?? ''),
          const SizedBox(height: 20),
          const Text('First caregiver: create the shared profile.'),
          TextField(
            controller: name,
            maxLength: 80,
            decoration: const InputDecoration(labelText: 'Baby’s name'),
          ),
          CheckboxListTile(
            value: import,
            onChanged: busy ? null : (v) => setState(() => import = v!),
            title: const Text('Import records from this device'),
          ),
          FilledButton(
            onPressed: busy ? null : () => perform(false),
            child: const Text('Create shared baby'),
          ),
          const SizedBox(height: 26),
          const Text('Joining another caregiver? Paste their invitation.'),
          TextField(
            controller: code,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Invitation code'),
          ),
          OutlinedButton(
            onPressed: busy ? null : () => perform(true),
            child: const Text('Join baby'),
          ),
          const Text(
            'Joining keeps this device’s original records separate. You can import them later from Account.',
          ),
          if (message != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(message!),
            ),
          if (busy) const Center(child: CircularProgressIndicator()),
          TextButton(
            onPressed: busy ? null : () => FirebaseAuth.instance.signOut(),
            child: const Text('Sign out'),
          ),
        ],
      ),
    ),
  );
}

class CloudAccount extends StatefulWidget {
  const CloudAccount({super.key, required this.store, this.onSignIn});
  final CloudStore? store;
  final VoidCallback? onSignIn;
  @override
  State<CloudAccount> createState() => _CloudAccountState();
}

class _CloudAccountState extends State<CloudAccount> {
  bool busy = false;
  String? message, invite;
  Future<void> action(Future<void> Function() fn) async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await fn();
    } catch (e) {
      if (mounted) setState(() => message = syncError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    return ListView(
      padding: const EdgeInsets.all(26),
      children: [
        Text('Account', style: serif(36)),
        const SizedBox(height: 20),
        if (store == null) ...[
          const Text('Your records are stored only on this device.'),
          FilledButton(
            onPressed: widget.onSignIn,
            child: const Text('Sign in to share a baby'),
          ),
        ] else ...[
          Text(FirebaseAuth.instance.currentUser?.email ?? ''),
          const SizedBox(height: 16),
          const Text(
            'Shared records refresh while the app is open. Saving changes requires internet. Cached records remain available offline.',
          ),
          if (store.uid == store.babyId) ...[
            const SizedBox(height: 20),
            FilledButton(
              onPressed: busy
                  ? null
                  : () => action(() async {
                      final value = await store.invite();
                      if (mounted) setState(() => invite = value);
                    }),
              child: const Text('Create caregiver invitation'),
            ),
            if (invite != null) ...[
              const Text(
                'Single use · expires in 7 days. Share only with the caregiver you want to add.',
              ),
              SelectableText(invite!),
              TextButton(
                onPressed: () =>
                    Clipboard.setData(ClipboardData(text: invite!)),
                child: const Text('Copy invitation'),
              ),
            ],
          ],
          const SizedBox(height: 20),
          OutlinedButton(
            onPressed: busy
                ? null
                : () => action(() async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text(
                          'Import this device’s original records?',
                        ),
                        content: const Text(
                          'Only import records belonging to this baby. Previously imported records will be skipped. The local copy is kept.',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: const Text('Cancel'),
                          ),
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('Import'),
                          ),
                        ],
                      ),
                    );
                    if (ok != true) return;
                    final n = await store.importLocal();
                    if (mounted)
                      setState(() => message = 'Imported $n records.');
                  }),
            child: const Text('Import original local records'),
          ),
          TextButton(
            onPressed: busy
                ? null
                : () => action(() async {
                    await clearLiveActivities();
                    await FirebaseAuth.instance.signOut();
                  }),
            child: const Text('Sign out'),
          ),
        ],
        if (message != null) Text(message!),
        if (busy) const Center(child: CircularProgressIndicator()),
      ],
    );
  }
}
