import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/store.dart';

void main() {
  test('realtime resubscribes when business changes', () {
    expect(AppController.realtimeNeedsResubscribe(null, 'biz-a'), isTrue);
    expect(AppController.realtimeNeedsResubscribe('biz-a', 'biz-b'), isTrue);
    expect(AppController.realtimeNeedsResubscribe('biz-a', 'biz-a'), isFalse);
  });
}
