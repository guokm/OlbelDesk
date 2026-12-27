import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/desktop_setting_page.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // The controlled side only locks on an explicit "Y": the checkbox must not look ticked before.
  test('the lock is shown as off until it is turned on', () {
    expect(option2bool(kOptionAutoPrivacyNotice, ''), isFalse);
    expect(option2bool(kOptionAutoPrivacyNotice, 'N'), isFalse);
    expect(option2bool(kOptionAutoPrivacyNotice, 'Y'), isTrue);
    expect(bool2option(kOptionAutoPrivacyNotice, true), 'Y');
    expect(
        option2bool(kOptionAutoPrivacyNotice,
            bool2option(kOptionAutoPrivacyNotice, false)),
        isFalse);
  });

  test('locking after remote control is off until it is turned on', () {
    expect(option2bool(kOptionLockAfterRemote, ''), isFalse);
    expect(option2bool(kOptionLockAfterRemote, 'Y'), isTrue);
    expect(bool2option(kOptionLockAfterRemote, true), 'Y');
  });

  test('a refused privacy mode is reported', () {
    ScreenLockBlock block(String mode, String privacy) =>
        screenLockBlock(accessMode: mode, enablePrivacyMode: privacy);
    expect(block('', ''), ScreenLockBlock.none);
    expect(block('', 'N'), ScreenLockBlock.privacyModeOff);
    expect(block('full', 'N'), ScreenLockBlock.none);
    expect(block('view', ''), ScreenLockBlock.viewOnly);
  });
}
