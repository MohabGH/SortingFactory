import 'package:flutter/widgets.dart';

import 'laptop_communication_service.dart';

/// Exposes the active [LaptopCommunicationService] to the widget tree.
class LaptopScope extends InheritedNotifier<LaptopCommunicationService> {
  const LaptopScope({
    super.key,
    required LaptopCommunicationService service,
    required super.child,
  }) : super(notifier: service);

  static LaptopCommunicationService of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<LaptopScope>();
    assert(scope != null, 'No LaptopScope found in the widget tree.');
    return scope!.notifier!;
  }

  static LaptopCommunicationService? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<LaptopScope>()?.notifier;
  }

  static LaptopCommunicationService read(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<LaptopScope>();
    assert(scope != null, 'No LaptopScope found in the widget tree.');
    return scope!.notifier!;
  }

  static LaptopCommunicationService? maybeRead(BuildContext context) {
    return context.getInheritedWidgetOfExactType<LaptopScope>()?.notifier;
  }
}
