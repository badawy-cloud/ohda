import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ohda/shared_widgets/app_widgets.dart';

void main() {
  testWidgets('LimitMeter shows label and bar', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: LimitMeter(fraction: 0.1, label: 'قرب يخلص')),
    ));
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('قرب يخلص'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  });
  testWidgets('PressableScale taps', (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: PressableScale(
              onTap: () => taps++, child: const Text('دوس'))),
    ));
    await tester.tap(find.text('دوس'));
    expect(taps, 1);
  });
}
