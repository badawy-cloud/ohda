import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/core/services/notification_service.dart';

void main() {
  test('clearRegistrar detaches token registrar and pending tap', () {
    final service = NotificationService.instance;
    service.setRegistrar((_) async {});
    service.pendingTarget =
        const NotificationTarget('delivery', entityId: 'old-account-order');
    expect(service.hasRegistrar, isTrue);

    service.clearRegistrar();

    expect(service.hasRegistrar, isFalse);
    expect(service.pendingTarget, isNull);
  });
}
