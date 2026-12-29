import 'package:cidpbuddy/core/database/database.dart';

/// One recorded batch and every dose taken from it, newest first.
typedef RecordedBatch = ({String batch, List<InfusionLogData> logs});

/// What was found for one batch number. Both lists are newest first.
typedef BatchResult = ({
  String query,
  List<InfusionLogData> exact,
  List<InfusionLogData> similar,
});

/// Looks up recalled batch numbers in the recorded doses.
///
/// Missing a recalled batch is worse than showing one too many, so numbers
/// that merely look alike are reported too, but kept apart from real matches.
abstract final class BatchSearch {
  /// Shorter input would match nearly everything.
  static const int minLength = 3;

  static final RegExp _separator = RegExp(r'[,;\n]');
  static final RegExp _label = RegExp(
    r'^\s*(LOT|BATCH|CHARGEN?|CH\.?\s*-?\s*B\.?)(?=[\s.:#-])',
    caseSensitive: false,
  );
  static final RegExp _noise = RegExp(r'[^\p{L}\p{N}]', unicode: true);

  /// Characters that are easily confused when read off a pack.
  static const Map<String, String> _lookalikes = {
    'O': '0', 'Q': '0', 'D': '0', 'I': '1', 'L': '1', //
    'Z': '2', 'S': '5', 'G': '6', 'B': '8',
  };

  /// The number without label, spaces, punctuation and case.
  static String normalize(String batch) =>
      batch.replaceFirst(_label, '').replaceAll(_noise, '').toUpperCase();

  /// The separate batch numbers in [input], without duplicates.
  static List<String> queries(String input) {
    final seen = <String>{};
    return [
      for (final part in input.split(_separator))
        if (normalize(part) case final key when key.isNotEmpty && seen.add(key))
          part.trim(),
    ];
  }

  static BatchResult find(String query, List<InfusionLogData> logs) {
    final wanted = normalize(query);
    final exact = <InfusionLogData>[];
    final similar = <InfusionLogData>[];
    if (wanted.length >= minLength) {
      for (final log in _newestFirst(logs)) {
        // One dose can come from several batches: "P123, P124".
        final recorded = queries(log.batchNumber ?? '').map(normalize);
        if (recorded.contains(wanted)) {
          exact.add(log);
        } else if (recorded.any((batch) => _isSimilar(batch, wanted))) {
          similar.add(log);
        }
      }
    }
    return (query: query, exact: exact, similar: similar);
  }

  /// Every recorded batch, the most recently used first.
  static List<RecordedBatch> recorded(List<InfusionLogData> logs) {
    final byKey = <String, RecordedBatch>{};
    for (final log in _newestFirst(logs)) {
      for (final batch in queries(log.batchNumber ?? '')) {
        byKey
            .putIfAbsent(normalize(batch), () => (batch: batch, logs: []))
            .logs
            .add(log);
      }
    }
    return byKey.values.toList();
  }

  /// Infusions nobody can look up, newest first. Tablets are left out: their
  /// batch is not asked for by default.
  static List<InfusionLogData> withoutBatch(
    List<InfusionLogData> logs,
    List<Medication> medications,
  ) {
    final infusionIds = {
      for (final m in medications)
        if (m.type == MedicationType.infusion) m.id,
    };
    return [
      for (final log in _newestFirst(logs))
        if (infusionIds.contains(log.medicationId) &&
            queries(log.batchNumber ?? '').isEmpty)
          log,
    ];
  }

  static List<InfusionLogData> _newestFirst(List<InfusionLogData> logs) =>
      [...logs]..sort((a, b) => b.date.compareTo(a.date));

  static bool _isSimilar(String a, String b) {
    if (a.length < minLength || b.length < minLength) return false;
    if (a.contains(b) || b.contains(a)) return true;
    final x = _fold(a);
    final y = _fold(b);
    return x.contains(y) || y.contains(x) || _isSlip(x, y);
  }

  static String _fold(String batch) =>
      batch.split('').map((c) => _lookalikes[c] ?? c).join();

  /// One character left out, or two neighbours swapped. A different digit is
  /// not a slip: that is how consecutive batches are told apart.
  static bool _isSlip(String a, String b) {
    if (a.length > b.length) return _isSlip(b, a);
    if (a.length < 5) return false;
    var i = 0;
    while (i < a.length && a[i] == b[i]) {
      i++;
    }
    if (b.length == a.length + 1) return a.substring(i) == b.substring(i + 1);
    return a.length == b.length &&
        i + 1 < a.length &&
        a[i] == b[i + 1] &&
        a[i + 1] == b[i] &&
        a.substring(i + 2) == b.substring(i + 2);
  }
}
