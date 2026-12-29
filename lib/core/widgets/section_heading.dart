import 'package:flutter/material.dart';

import 'package:cidpbuddy/core/theme/app_colors.dart';

/// Heading of a section within a page. The one style for all of them.
class SectionHeading extends StatelessWidget {
  const SectionHeading(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(
      text,
      style: TextStyle(
        fontSize: 18,
        fontWeight: FontWeight.bold,
        color: AppStatusColors.of(context).accentText,
      ),
    ),
  );
}
