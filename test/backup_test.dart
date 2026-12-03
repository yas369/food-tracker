import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:platecheck/models.dart';
import 'package:platecheck/services/backup.dart';
import 'package:platecheck/store.dart';

import 'fakes.dart';

class BackupStorage extends MemoryStorage {
  String? recovery;
  bool failWrites = false;

  @override
  Future<void> save(AppData data) async {
    if (failWrites) throw StateError('Disk full');
    await super.save(data);
  }

  @override
  Future<void> saveRecovery(AppData data) async {
    recovery = jsonEncode(data.toJson());
  }

  @override
  Future<String?> readRecovery() async => recovery;

  @override
  Future<void> clearRecovery() async {
    recovery = null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('rejects unrelated JSON, invalid days and malformed rows', () {
    expect(decodeBackup('{"log":{}}'), isNull);
    final data = AppData().toJson();
    data['log'] = {'2026-02-30': []};
    expect(decodeBackup(jsonEncode(data)), isNull);
    data['log'] = {'2026-02-01': [null]};
    expect(decodeBackup(jsonEncode(data)), isNull);
  });

  test('accepts the web v1 backup shape and current backups', () {
    const old = '{"profile":null,"settings":{},"customFoods":[],"log":{}, "fired":{}}';
    expect(decodeBackup(old), isNotNull);
    expect(decodeBackup(jsonEncode(AppData().toJson())), isNotNull);
  });

  testWidgets('failed restore leaves current data, successful restore keeps a recovery copy', (tester) async {
    final storage = BackupStorage();
    final store = AppStore(storage: storage, notifications: FakeNotifications(), steps: FakeSteps());
    store.replaceData(AppData(me: Me(name: 'Original')));
    final raw = jsonEncode(AppData(me: Me(name: 'Imported')).toJson());

    storage.failWrites = true;
    expect(await store.importBackup(raw), RestoreResult.failed);
    expect(store.d.me.name, 'Original');

    storage.failWrites = false;
    expect(await store.importBackup(raw), RestoreResult.restored);
    expect(store.d.me.name, 'Imported');
    expect(decodeBackup(storage.saved!)!.me.name, 'Imported');
    expect(await store.restorePrevious(), RestoreResult.restored);
    expect(store.d.me.name, 'Original');
    expect(await store.eraseAll(), isTrue);
    expect(await store.restorePrevious(), RestoreResult.missing);

    await tester.pump(const Duration(seconds: 1));
    store.dispose();
  });

  testWidgets('write failure stays visible until a retry succeeds', (tester) async {
    final storage = BackupStorage()..failWrites = true;
    final store = AppStore(storage: storage, notifications: FakeNotifications(), steps: FakeSteps());
    store.replaceData(AppData());
    store.setNamePhoto('Unsaved', '');
    await store.flush();
    expect(store.saveFailed, isTrue);

    storage.failWrites = false;
    store.save(reminders: false);
    await store.flush();
    expect(store.saveFailed, isFalse);
    expect(decodeBackup(storage.saved!)!.me.name, 'Unsaved');
    store.dispose();
  });

  testWidgets('new plans do not change the previous day’s recorded target', (tester) async {
    var now = DateTime(2026, 10, 24, 12);
    final storage = BackupStorage();
    final store = AppStore(storage: storage, notifications: FakeNotifications(), steps: FakeSteps(), clock: () => now);
    store.replaceData(AppData(profile: Profile(override: 1800)));
    store.save(reminders: false);
    now = DateTime(2026, 10, 25, 12);
    store.setProfile(Profile(override: 2200));

    expect(store.c.dailyTarget('2026-10-24'), 1800);
    expect(store.c.dailyTarget('2026-10-25'), 2200);
    await store.flush();
    expect(decodeBackup(storage.saved!)!.dailyTargets['2026-10-24'], 1800);
    await tester.pump(const Duration(seconds: 1));
    store.dispose();
  });
}
