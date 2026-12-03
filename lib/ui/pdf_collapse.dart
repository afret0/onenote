import 'package:flutter/material.dart';

class PdfCollapseScope extends InheritedWidget {
  const PdfCollapseScope({
    super.key,
    required this.collapsed,
    required super.child,
  });

  final Map<String, bool> collapsed;

  static PdfCollapseScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PdfCollapseScope>();

  @override
  bool updateShouldNotify(PdfCollapseScope oldWidget) =>
      !identical(collapsed, oldWidget.collapsed);
}

bool pdfCollapsedOf(BuildContext context, String id) =>
    PdfCollapseScope.maybeOf(context)?.collapsed[id] ?? true;