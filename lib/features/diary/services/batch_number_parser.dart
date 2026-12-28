/// Finds the batch number in what the camera delivers: the lines of a
/// photographed label, or the content of a scanned code.
///
/// The batch number is what a recall is traced by, so every method here
/// returns null rather than something that merely looks similar.
abstract final class BatchNumberParser {
  static final RegExp _label = RegExp(
    r'\bLOT\b|\bCH\.?\s*-?\s*B\b\.?|\bBATCH\b|\bCHARGEN?\b',
    caseSensitive: false,
  );
  static final RegExp _token = RegExp(r'[A-Z0-9][A-Z0-9\-/]{2,}');
  static final RegExp _digit = RegExp(r'\d');
  static final RegExp _letter = RegExp(r'[A-Z]');
  static final RegExp _candidate = RegExp(r'\b[A-Z0-9]{6,12}\b');

  /// Other numbers printed on a pack.
  static final RegExp _otherNumber = RegExp(
    r'\b(PZN|GTIN|PC|SN|NTIN|EXP|VERW)\b',
    caseSensitive: false,
  );

  /// [lines] in reading order. A number next to (or right below) a batch label
  /// always wins over unlabelled text, wherever it is on the pack.
  static String? fromLabel(List<String> lines) {
    for (var i = 0; i < lines.length; i++) {
      final labels = _label.allMatches(lines[i]);
      if (labels.isEmpty) continue;
      final sameLine = _firstToken(lines[i].substring(labels.last.end));
      if (sameLine != null) return sameLine;
      if (i + 1 < lines.length && !_otherNumber.hasMatch(lines[i + 1])) {
        final nextLine = _firstToken(lines[i + 1]);
        if (nextLine != null) return nextLine;
      }
    }

    // Unlabelled: needs a digit, or every capitalised product name matches.
    // Letters *and* digits are the better sign of a batch number.
    final candidates = [
      for (final line in lines)
        if (!_otherNumber.hasMatch(line))
          for (final match in _candidate.allMatches(line))
            if (_digit.hasMatch(match[0]!)) match[0]!,
    ];
    return candidates.where(_letter.hasMatch).firstOrNull ??
        candidates.firstOrNull;
  }

  static String? _firstToken(String text) => _token
      .allMatches(text.toUpperCase())
      .map((m) => m[0]!)
      .where(_digit.hasMatch)
      .firstOrNull;

  static const String _groupSeparator = '\u001d';

  /// The batch number from a scanned code.
  ///
  /// Prescription packs in the EU carry a DataMatrix that combines product
  /// code, serial number, expiry date and batch — in the GS1 or the IFA
  /// format. For those, only the batch is returned, or null if it cannot be
  /// told apart. Any other code is returned as it is.
  static String? fromCode(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    if (text.startsWith('[)>') ||
        text.startsWith('9N') && text.contains(_groupSeparator)) {
      return _fromIfa(text);
    }

    var gs1 = text.replaceFirst(RegExp(r'^\](d2|C1|Q3|e0)'), '');
    while (gs1.startsWith(_groupSeparator)) {
      gs1 = gs1.substring(1);
    }
    // Some readers print the identifiers in brackets: (01)…(10)…
    if (RegExp(r'^\(01\)\d{14}').hasMatch(gs1)) {
      return _clean(RegExp(r'\(10\)([^(]+)').firstMatch(gs1)?[1]);
    }
    if (RegExp(r'^01\d{14}').hasMatch(gs1) &&
        _hasValidCheckDigit(gs1.substring(2, 16))) {
      return _fromGs1(gs1);
    }
    return text;
  }

  /// IFA: fields separated by control characters, the batch behind `1T`.
  static String? _fromIfa(String text) {
    for (final field in text.split(RegExp(r'[\u001c-\u001e\u0004]'))) {
      if (field.startsWith('1T')) return _clean(field.substring(2));
    }
    return null;
  }

  /// GS1: identifiers with a fixed length follow each other directly, the
  /// others run up to a separator.
  static String? _fromGs1(String text) {
    const fixed = {
      '00': 18, '01': 14, '02': 14, '11': 6, '12': 6, '13': 6, //
      '15': 6, '16': 6, '17': 6, '20': 2,
    };
    var rest = text;
    while (rest.length > 2) {
      final id = rest.substring(0, 2);
      final length = fixed[id];
      if (length != null) {
        if (rest.length < 2 + length) return null;
        rest = rest.substring(2 + length);
        if (rest.startsWith(_groupSeparator)) rest = rest.substring(1);
        continue;
      }
      final end = rest.indexOf(_groupSeparator);
      if (id == '10') {
        return _clean(rest.substring(2, end < 0 ? rest.length : end));
      }
      // Without a separator there is no telling where this field ends.
      if (end < 0) return null;
      rest = rest.substring(end + 1);
    }
    return null;
  }

  /// GS1 allows at most 20 characters; more means something was run together.
  static String? _clean(String? value) {
    final batch = value?.trim() ?? '';
    return batch.isEmpty || batch.length > 20 ? null : batch;
  }

  static bool _hasValidCheckDigit(String gtin) {
    var sum = 0;
    for (var i = 0; i < 13; i++) {
      sum += int.parse(gtin[i]) * (i.isEven ? 3 : 1);
    }
    return (10 - sum % 10) % 10 == int.parse(gtin[13]);
  }
}
