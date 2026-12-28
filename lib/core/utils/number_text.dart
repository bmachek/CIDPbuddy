/// Text-field representation of a stored number: `4` rather than `4.0`, and
/// `2.5` unchanged. Rounding here would silently change the patient's data the
/// next time the form is saved, so only binary noise beyond the fourth decimal
/// (`0.30000000000000004`) is dropped.
String numberText(num? value) {
  if (value == null) return '';
  if (value is int || value == value.roundToDouble()) {
    return value.toInt().toString();
  }
  return value
      .toStringAsFixed(4)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}
