import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/desktop/widgets/home_scroll_pane.dart';

void main() {
  testWidgets('short window reaches controls and resizes without clipping',
      (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(558, 474));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: HomeScrollPane(
      header: const [SizedBox(height: 520), Text('Connect')],
      devices: ListView.builder(
          itemCount: 40, itemBuilder: (_, i) => Text('Device $i')),
    ))));
    final bar = tester.widget<Scrollbar>(find.byType(Scrollbar).first);
    expect(bar.thumbVisibility, true);
    expect(bar.interactive, true);
    expect(bar.controller!.position.maxScrollExtent, greaterThan(0));
    expect(find.text('Connect').hitTestable(), findsNothing);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.text('Connect').hitTestable(), findsOneWidget);
    expect(find.text('Device 0').hitTestable(), findsOneWidget);
    await tester.binding.setSurfaceSize(const Size(1050, 900));
    await tester.pumpAndSettle();
    expect(bar.controller!.position.maxScrollExtent, 0);
    expect(tester.takeException(), isNull);
  });
}
