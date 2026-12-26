import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Phase 1 Brand Blue Theme & ColorThemeExtension', () {
    test('MyTheme uses refined brand blue accent for light theme', () {
      expect(MyTheme.accent, const Color(0xFF2563EB));
      expect(MyTheme.lightTheme.colorScheme.primary, const Color(0xFF2563EB));
    });

    test('ColorThemeExtension.lerp interpolates each field independently', () {
      const a = ColorThemeExtension(
        border: Color(0xFF000000),
        border2: Color(0xFF000000),
        border3: Color(0xFF000000),
        highlight: Color(0xFF000000),
        drag_indicator: Color(0xFF000000),
        shadow: Color(0xFF000000),
        errorBannerBg: Color(0xFFFF0000),
        me: Color(0xFF00FF00),
        toastBg: Color(0xFF0000FF),
        toastText: Color(0xFFFFFFFF),
        divider: Color(0xFF101010),
      );
      const b = ColorThemeExtension(
        border: Color(0xFF000000),
        border2: Color(0xFF000000),
        border3: Color(0xFF000000),
        highlight: Color(0xFF000000),
        drag_indicator: Color(0xFF000000),
        shadow: Color(0xFF000000),
        errorBannerBg: Color(0xFFFF0000),
        me: Color(0xFF00FF00),
        toastBg: Color(0xFF0000FF),
        toastText: Color(0xFFFFFFFF),
        divider: Color(0xFF101010),
      );
      final lerped = a.lerp(b, 0.5) as ColorThemeExtension;
      expect(lerped.errorBannerBg, const Color(0xFFFF0000));
      expect(lerped.me, const Color(0xFF00FF00));
      expect(lerped.toastBg, const Color(0xFF0000FF));
      expect(lerped.toastText, const Color(0xFFFFFFFF));
      expect(lerped.divider, const Color(0xFF101010));
    });
  });

  group('Phase 1 ID formatter paste hygiene', () {
    test('formats and trims pasted IDs containing spaces and newlines', () {
      expect(trimID(' 123 456 789\n'), '123456789');
      expect(formatID('123456789'), '123 456 789');
      final formatter = IDTextInputFormatter();
      final out = formatter.formatEditUpdate(
        const TextEditingValue(text: ''),
        const TextEditingValue(
          text: ' 123 456 789\n',
          selection: TextSelection.collapsed(offset: 13),
        ),
      );
      expect(out.text, '123 456 789');
      expect(out.selection.baseOffset, inInclusiveRange(0, out.text.length));
    });
  });
}
