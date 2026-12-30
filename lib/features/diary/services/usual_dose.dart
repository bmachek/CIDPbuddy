import 'package:flutter/widgets.dart';

import 'package:cidpbuddy/core/database/database.dart';
import 'package:cidpbuddy/core/utils/number_text.dart';

/// Fills an empty dose field with the dose the patient's own schedule names.
///
/// Without a schedule the field stays empty: a made-up number is too easily
/// saved unread and would end up in the treatment record.
class UsualDosePrefill {
  UsualDosePrefill(this._db, this._controller);

  final AppDatabase _db;
  final TextEditingController _controller;
  String _filled = '';
  int? _medicationId;

  /// Call when [medicationId] is picked. Never overwrites a typed dose.
  Future<void> select(int medicationId) async {
    _medicationId = medicationId;
    final double? dose;
    try {
      dose = await _db.usualDose(medicationId);
    } catch (e) {
      debugPrint('UsualDosePrefill: $e');
      return;
    }
    if (_medicationId != medicationId || _controller.text != _filled) return;
    _filled = numberText(dose);
    _controller.text = _filled;
  }

  /// Call before the controller is disposed.
  void dispose() => _medicationId = null;
}
