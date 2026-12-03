// The app's state: the saved data plus everything that changes it. Every
// change saves to the phone; changes that affect reminders re-plan them.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;

import 'logic.dart';
import 'models.dart';
import 'reminders.dart';
import 'services/backup.dart';
import 'services/notifications.dart';
import 'services/steps.dart';
import 'services/storage.dart';

enum RestoreResult { restored, invalid, missing, failed }

class AppStore extends ChangeNotifier {
  AppStore({Storage? storage, Notifications? notifications, StepSensor? steps, DateTime Function()? clock})
      : storage = storage ?? Storage(),
        notifications = notifications ?? Notifications(),
        steps = steps ?? StepSensor(),
        _clock = clock ?? DateTime.now {
    this.steps.clock = _clock;
  }

  final Storage storage;
  final Notifications notifications;
  final StepSensor steps;
  final DateTime Function() _clock;

  AppData d = AppData();
  late Calc c = Calc(d, currentDay: () => today);
  bool loaded = false;

  // Reminder status, for the Me screen.
  bool notifAllowed = false;
  bool exactAllowed = true;
  int reminderCount = 0;

  DateTime get now => _clock();
  String get today => keyOf(now);

  ThemeMode get themeMode => d.settings.theme == 'light'
      ? ThemeMode.light
      : d.settings.theme == 'dark'
          ? ThemeMode.dark
          : ThemeMode.system;

  Future<void> init() async {
    d = await storage.load();
    c = Calc(d, currentDay: () => today);
    _captureTargets();
    loaded = true;
    notifyListeners();
    try {
      await notifications.init();
      await refreshPermissions();
      await reschedule();
    } catch (_) {}
    steps.onChange = notifyListeners;
    await resumeSteps();
  }

  // ---------- Saving ----------

  Future<void> _saving = Future.value();
  Timer? _plan;
  bool saveFailed = false;
  bool restoring = false;

  void _captureTargets([Calc? calc]) {
    final source = calc ?? c;
    final data = source.d;
    for (final day in data.log.keys) {
      if (day != today && !data.dailyTargets.containsKey(day)) {
        final target = source.liveTarget(day);
        if (target > 0) data.dailyTargets[day] = target;
      }
    }
    final target = source.liveTarget(today);
    if (target > 0) data.dailyTargets[today] = target;
  }

  void _updateSaveStatus(bool failed) {
    if (saveFailed == failed) return;
    saveFailed = failed;
    notifyListeners();
  }

  /// Save now; re-plan reminders shortly after (several quick changes → one re-plan).
  void save({bool reminders = true}) {
    if (restoring) return;
    _captureTargets();
    d.savedAt = now.millisecondsSinceEpoch;
    final snapshot = AppData.fromJson(jsonDecode(jsonEncode(d.toJson())));
    _saving = _saving.then((_) async {
      try {
        await storage.save(snapshot);
        _updateSaveStatus(false);
      } catch (_) {
        _updateSaveStatus(true);
      }
    });
    if (reminders) {
      _plan?.cancel();
      _plan = Timer(const Duration(milliseconds: 800), reschedule);
    }
    notifyListeners();
  }

  Future<void> flush() => _saving;

  Future<void> refreshPermissions() async {
    notifAllowed = await notifications.allowed;
    exactAllowed = await notifications.exactAllowed;
  }

  Future<void> reschedule() async {
    try {
      await refreshPermissions();
      reminderCount = await notifications.replaceAll(planReminders(c, now));
    } catch (_) {
      reminderCount = 0;
    }
    notifyListeners();
  }

  Future<void> requestNotifications() async {
    await notifications.request();
    await reschedule();
  }

  Future<void> requestExact() async {
    await notifications.requestExact();
    await reschedule();
  }

  // ---------- Food log ----------

  void addEntries(String day, List<Entry> list) {
    d.log.putIfAbsent(day, () => []).addAll(list);
    save();
  }

  Entry removeEntry(String day, int i) {
    final list = d.log[day]!;
    final e = list.removeAt(i);
    if (list.isEmpty) d.log.remove(day);
    save();
    return e;
  }

  /// Put back an entry that was just removed (undo).
  void restoreEntry(String day, int i, Entry e) {
    final list = d.log.putIfAbsent(day, () => []);
    list.insert(i.clamp(0, list.length), e);
    save();
  }

  /// Remove everything logged together in one go (undo of a log).
  void removeBatch(String day, String b) {
    final list = d.log[day];
    if (list == null) return;
    list.removeWhere((e) => e.b == b);
    if (list.isEmpty) d.log.remove(day);
    save();
  }

  /// Change how much of a logged food was eaten.
  void setEntryQty(String day, int i, double qty) {
    final e = d.log[day]![i];
    d.log[day]![i] = Entry(f: e.f, name: e.name, unit: e.unit, kcal: e.kcal, tags: e.tags, qty: qty, meal: e.meal, hunger: e.hunger, b: e.b, t: e.t);
    save();
  }

  String newBatch() => DateTime.now().millisecondsSinceEpoch.toRadixString(36);

  /// The batch id of the last planned meal logged, so it can be undone.
  String? lastBatch;

  int? logPlan(String meal) {
    final plan = c.planFor(today, meal);
    if (plan == null) return null;
    final b = lastBatch = newBatch();
    final t = now.millisecondsSinceEpoch;
    addEntries(today, [
      for (final x in plan.items)
        Entry(f: x.f.id, name: x.name, unit: x.f.unit, kcal: x.f.kcal, tags: x.f.tags, qty: x.qty, meal: meal, hunger: null, b: b, t: t),
    ]);
    return plan.kcal;
  }

  void nextOption(String day, String meal) {
    c.nextOption(day, meal, today);
    save(reminders: false);
  }

  void addCustomFood(Food f) {
    d.customFoods.insert(0, f);
    save(reminders: false);
  }

  Future<void> waitTenMinutes() => notifications.scheduleOnce(idWait, '10 minutes are up',
      'Still hungry? Then eat, and log it. If the craving has passed, you just skipped a snack.', now.add(const Duration(minutes: 10)),
      payload: 'snack');

  // ---------- Profile and choices ----------

  void setProfile(Profile p) {
    d.profile = p;
    save();
  }

  void finishOnboarding({required String name, required String photo, required String pref, required List<String> pantry}) {
    d.me
      ..name = name
      ..photo = photo
      ..onboarded = true
      ..since = d.me.since == 0 ? now.millisecondsSinceEpoch : d.me.since;
    d.settings.dietPref = pref;
    d.pantry = pantry;
    save();
  }

  void setNamePhoto(String name, String photo) {
    d.me
      ..name = name
      ..photo = photo;
    save(reminders: false);
  }

  void setDietPref(String pref) {
    d.settings.dietPref = pref;
    save(reminders: false);
  }

  void setPantry(List<String> items) {
    d.pantry = items;
    save(reminders: false);
  }

  void setReminder(int i, {bool? on, String? time}) {
    final r = d.settings.reminders[i];
    if (on != null) r.on = on;
    if (time != null) r.time = time;
    save();
  }

  void setHungerCheck(bool v) {
    d.settings.hungerCheck = v;
    save(reminders: false);
  }

  void setTheme(String t) {
    d.settings.theme = t;
    save(reminders: false);
  }

  // ---------- Move ----------

  int _stepsSavedAt = 0;
  bool _stepsUnsaved = false;

  /// A reading while the app is open. While walking one arrives with every
  /// step, so the screen updates each time but the save file at most every
  /// 30 seconds. An unsaved reading isn't lost: the counter is a running total,
  /// so the next reading after a restart makes up the difference.
  void _onSteps(double count, int boot, int at) {
    if (restoring) return;
    recordSteps(d.move, count, boot, at, today);
    final t = DateTime.now().millisecondsSinceEpoch;
    if (t - _stepsSavedAt > 30000) {
      _stepsSavedAt = t;
      _stepsUnsaved = false;
      save(reminders: false);
    } else {
      _stepsUnsaved = true;
      notifyListeners();
    }
  }

  /// Save a step reading still waiting (when the app goes to the background).
  void saveSteps() {
    if (!_stepsUnsaved) return;
    _stepsUnsaved = false;
    _stepsSavedAt = DateTime.now().millisecondsSinceEpoch;
    save(reminders: false);
  }

  /// On start and whenever the app comes back: pick up a permission allowed
  /// in Android settings meanwhile, and start counting again if it stopped.
  ///
  /// Also takes in the steps counted in the background while the app was
  /// closed, and keeps background counting on (or off) as chosen.
  Future<void> resumeSteps() async {
    await steps.checkPermission();
    if (d.move.on && steps.granted) {
      if (d.move.background) await steps.checkBackground(); // before restarting it
      d.move.background ? await steps.startBackground() : await steps.stopBackground();
      await steps.checkBattery();
      final queued = await steps.takeBackgroundReadings();
      if (queued.isNotEmpty) {
        for (final (count, boot, at) in [...queued]..sort((a, b) => a.$3.compareTo(b.$3))) {
          recordSteps(d.move, count, boot, at, today);
        }
        save(); // the day's limit may have grown, so re-plan reminders too
      }
    }
    if (d.move.on) steps.start(_onSteps);
    notifyListeners();
  }

  Future<void> setBackgroundSteps(bool v) async {
    d.move.background = v;
    save(reminders: false);
    v ? await steps.startBackground() : await steps.stopBackground();
    notifyListeners();
  }

  Future<void> startMove() async {
    await steps.requestPermission();
    d.move
      ..on = true
      ..credit = true;
    save();
    await resumeSteps();
  }

  void setCredit(bool v) {
    d.move.credit = v;
    save();
  }

  /// A measured stride in cm, or null to go back to the estimate from height.
  void setStride(double? cm) {
    d.move.stride = cm;
    save(reminders: false);
  }

  void setStepGoal(int g) {
    d.move.goal = g.clamp(1000, 30000);
    save(reminders: false);
  }

  void setManualSteps(int? v) {
    if (v == null) {
      d.move.manual.remove(today);
    } else {
      d.move.manual[today] = v.clamp(0, 100000);
      if (!d.move.on) {
        d.move
          ..on = true
          ..credit = true;
      }
    }
    save();
  }

  void addWorkout(String id, int minutes) {
    d.move.workouts.putIfAbsent(today, () => []).add(Workout(id, minutes, now.millisecondsSinceEpoch));
    save();
  }

  Workout? removeWorkout(int i) {
    final w = d.move.workouts[today]?.removeAt(i);
    save();
    return w;
  }

  void restoreWorkout(int i, Workout w) {
    final list = d.move.workouts.putIfAbsent(today, () => []);
    list.insert(i.clamp(0, list.length), w);
    save();
  }

  // ---------- Data ----------

  Future<RestoreResult> importBackup(String raw) async {
    final backup = decodeBackup(raw);
    if (backup == null) return RestoreResult.invalid;
    return await _replaceData(backup, preserveCurrent: true) ? RestoreResult.restored : RestoreResult.failed;
  }

  Future<RestoreResult> restorePrevious() async {
    try {
      final raw = await storage.readRecovery();
      return raw == null ? RestoreResult.missing : await importBackup(raw);
    } catch (_) {
      return RestoreResult.failed;
    }
  }

  Future<bool> eraseAll() => _replaceData(AppData(), preserveCurrent: false);

  Future<bool> _replaceData(AppData replacement, {required bool preserveCurrent}) async {
    if (restoring) return false;
    restoring = true;
    notifyListeners();
    try {
      await _saving;
      if (preserveCurrent) {
        await storage.saveRecovery(d);
      } else {
        await storage.clearRecovery();
      }
      replacement.savedAt = now.millisecondsSinceEpoch;
      final next = Calc(replacement, currentDay: () => today);
      _captureTargets(next);
      await storage.save(replacement);
      d = replacement;
      c = next;
      _updateSaveStatus(false);
      _plan?.cancel();
      _plan = Timer(const Duration(milliseconds: 800), reschedule);
      return true;
    } catch (_) {
      return false;
    } finally {
      restoring = false;
      notifyListeners();
    }
  }

  // ---------- Setup-time helpers used by tests ----------

  @visibleForTesting
  void replaceData(AppData data) {
    d = data;
    c = Calc(d, currentDay: () => today);
    _captureTargets();
    loaded = true;
    notifyListeners();
  }
}
