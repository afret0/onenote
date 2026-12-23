import 'package:flutter/material.dart';

class MdCollapseScope extends InheritedWidget {
  const MdCollapseScope({
    super.key,
    required this.collapsed,
    required super.child,
  });

  final Map<String, bool> collapsed;

  static MdCollapseScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MdCollapseScope>();

  @override
  bool updateShouldNotify(MdCollapseScope oldWidget) =>
      !identical(collapsed, oldWidget.collapsed);
}

bool mdCollapsedOf(BuildContext context, String id) =>
    MdCollapseScope.maybeOf(context)?.collapsed[id] ?? true;