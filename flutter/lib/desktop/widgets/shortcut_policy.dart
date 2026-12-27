import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';

const _grab = 'Input source 1';
const _noGrab = 'Input source 2';

/// Who gets shortcuts like Command+Tab, Command+Space or Alt+Tab while a remote window has the
/// focus. Ordinary ones like Command+C always go to the remote computer.
enum ShortcutPolicy {
  local('快捷键：本机优先（⌘Tab、⌘空格等留给本机）'),
  remote('快捷键：远程优先（全部发送到对方）'),
  auto('快捷键：自动（全屏时远程优先，窗口时本机优先）');

  const ShortcutPolicy(this.label);
  final String label;

  static const _key = 'olbel-shortcut-policy';

  /// Without a choice made here, whatever [inputSource] was set before stays in force.
  static ShortcutPolicy load(String inputSource) {
    final raw = bind.mainGetLocalOption(key: _key);
    return values.where((p) => p.name == raw).firstOrNull ??
        (inputSource == _grab ? remote : local);
  }

  Future<void> save() => bind.mainSetLocalOption(key: _key, value: name);

  String inputSource({required bool fullscreen}) => switch (this) {
        local => _noGrab,
        remote => _grab,
        auto => fullscreen ? _grab : _noGrab,
      };
}

String effectiveMacInputSource(String requested,
    {required bool canMonitor, required bool canControl}) {
  return canMonitor && canControl ? requested : _noGrab;
}

/// Puts the policy into effect for the window of [ffi]. Only grabbing takes shortcuts away from the
/// system, and it ends whenever the pointer or the focus leaves the remote picture.
Future<void> applyShortcutPolicy(FFI ffi) async {
  final current = stateGlobal.getInputSource(force: true);
  var wanted = ShortcutPolicy.load(current)
      .inputSource(fullscreen: stateGlobal.fullscreen.value);
  if (isMacOS && wanted == _grab) {
    wanted = effectiveMacInputSource(wanted,
        canMonitor: bind.mainIsCanInputMonitoring(prompt: false),
        canControl: bind.mainIsProcessTrusted(prompt: false));
    if (wanted == _noGrab) {
      showToast('已使用窗口键盘输入，点击远程画面即可打字。系统快捷键保留在本机');
    }
  }
  if (wanted == current) return;
  await stateGlobal.setInputSource(ffi.sessionId, wanted);
  // Release native input; see the macOS trade-offs in RemotePage.
  if (isMacOS) ffi.inputModel.enterOrLeave(false);
  await ffi.ffiModel.checkDesktopKeyboardMode();
  await ffi.inputModel.updateKeyboardMode();
}

/// The next step of the zoom buttons after [now] percent.
int nextZoom(int now, bool larger, List<int> steps) => larger
    ? steps.firstWhere((s) => s > now, orElse: () => steps.last)
    : steps.lastWhere((s) => s < now, orElse: () => steps.first);
