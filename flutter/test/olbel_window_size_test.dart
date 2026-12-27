import 'package:flutter_hbb/common.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only small, ordinary windows are enlarged once', () {
    bool small(double w, double h, {bool max = false, bool full = false}) =>
        isBelowDefaultMainWindow(LastWindowPosition(w, h, 10, 10, max, full));
    expect(small(751, 502), isTrue);
    expect(small(800, 600), isTrue);
    expect(small(1300, 600), isTrue);
    expect(small(1200, 760), isFalse);
    expect(small(1500, 870), isFalse);
    expect(small(751, 502, max: true), isFalse);
    expect(small(751, 502, full: true), isFalse);
  });
}
