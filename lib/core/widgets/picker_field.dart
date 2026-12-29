import 'package:flutter/material.dart';

/// Looks like the text fields around it, but opens a picker: for dates and
/// times.
class PickerField extends StatelessWidget {
  const PickerField({
    super.key,
    required this.value,
    required this.icon,
    required this.onTap,
    this.label,
  });

  final String value;
  final IconData icon;
  final VoidCallback onTap;
  final String? label;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: InputDecorator(
        decoration: InputDecoration(labelText: label, prefixIcon: Icon(icon)),
        child: Text(value, style: Theme.of(context).textTheme.bodyLarge),
      ),
    ),
  );
}
