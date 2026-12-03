import 'dart:convert';

import '../models.dart';

final _date = RegExp(r'^\d{4}-\d{2}-\d{2}$');
final _time = RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d$');

/// Read both the original web backup and the current, unwrapped JSON format.
AppData? decodeBackup(String raw) {
  try {
    final data = jsonDecode(raw);
    if (data is! Map<String, dynamic> ||
        data['log'] is! Map<String, dynamic> ||
        data['settings'] is! Map<String, dynamic> ||
        data['customFoods'] is! List ||
        data['fired'] is! Map<String, dynamic> ||
        !data.containsKey('profile')) {
      return null;
    }
    for (final day in (data['log'] as Map<String, dynamic>).entries) {
      final parsed = DateTime.tryParse(day.key);
      if (!_date.hasMatch(day.key) ||
          parsed == null ||
          !parsed.toIso8601String().startsWith(day.key) ||
          day.value is! List ||
          (day.value as List).any((item) => !_validFood(item, logged: true))) {
        return null;
      }
    }
    if ((data['customFoods'] as List).any((item) => !_validFood(item))) return null;
    if (data['settings']['reminders'] case final Object reminders) {
      if (reminders is! List ||
          reminders.any((item) => item is! Map || item['time'] is! String || !_time.hasMatch(item['time'] as String))) {
        return null;
      }
    }
    return AppData.fromJson(data);
  } on Object {
    return null;
  }
}

bool _validFood(Object? item, {bool logged = false}) {
  if (item is! Map || item['name'] is! String || (item['name'] as String).trim().isEmpty) return false;
  if (item[logged ? 'f' : 'id'] is! String) return false;
  final kcal = num.tryParse('${item['kcal']}');
  if (kcal == null || !kcal.isFinite || kcal < 0) return false;
  if (!logged) return true;
  final qty = num.tryParse('${item['qty']}');
  return qty != null && qty.isFinite && qty > 0;
}
