import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/main.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:window_manager/window_manager.dart';

enum SystemWindowTheme { light, dark }

/// The platform channel for RustDesk.
class RdPlatformChannel {
  RdPlatformChannel._();

  static final RdPlatformChannel _windowUtil = RdPlatformChannel._();

  static RdPlatformChannel get instance => _windowUtil;

  final MethodChannel _hostMethodChannel =
      MethodChannel("org.rustdesk.rustdesk/host");
  final MethodChannel _shortcutsInhibitChannel =
      MethodChannel("org.rustdesk.rustdesk/shortcuts_inhibit");
  final MethodChannel _windowChannel =
      MethodChannel("org.rustdesk.rustdesk/window");

  final MethodChannel _backgroundChannel =
      MethodChannel("com.olbel.desk/background");

  /// Keep running with only a menu bar icon, after the main window was closed.
  Future<void> enterBackground() async {
    assert(isMacOS);
    final name = bind.mainGetAppNameSync();
    await _backgroundChannel.invokeMethod("enter", {
      "name": name,
      "open": "打开 $name",
      "status": "查看连接状态",
      "settings": translate('Settings'),
      "quit": "${translate('Quit')} $name",
    });
    _onBackground?.call(true);
    await windowManager.setSkipTaskbar(true);
  }

  void Function(bool active)? _onBackground;

  /// Takes the requests of the menu bar item and of quitting. [confirmQuit] returns a question for
  /// the user, or an empty string to quit at once.
  Future<void> initBackground({
    required Future<void> Function() onOpen,
    required Future<void> Function() onSettings,
    required Future<void> Function() onStatus,
    required Future<String> Function() confirmQuit,
    required Future<void> Function() prepareQuit,
    required void Function(bool active) onBackground,
  }) async {
    assert(isMacOS);
    _onBackground = onBackground;
    _backgroundChannel.setMethodCallHandler((call) async {
      switch (call.method) {
        case "open":
          await onOpen();
        case "settings":
          await onSettings();
        case "status":
          await onStatus();
        case "confirmQuit":
          return await confirmQuit();
        case "prepareQuit":
          await prepareQuit();
        default:
          throw MissingPluginException();
      }
    });
    await _backgroundChannel.invokeMethod("ready");
  }

  Future<void> setBackgroundStatus(String text) =>
      _backgroundChannel.invokeMethod("setStatus", text);

  /// Quit as if chosen from the menu: asks first when a connection would end.
  Future<void> requestQuit() => _backgroundChannel.invokeMethod("quit");

  /// 'enabled', 'disabled', 'needsApproval' or 'unsupported'.
  Future<String> loginItemState() async =>
      await _backgroundChannel.invokeMethod<String>("loginItem") ??
      'unsupported';

  /// Throws a [PlatformException] when macOS refuses.
  Future<String> setLoginItem(bool enabled) async =>
      await _backgroundChannel.invokeMethod<String>("setLoginItem", enabled) ??
      'unsupported';

  /// Back to a normal application with a Dock icon.
  Future<void> leaveBackground() async {
    assert(isMacOS);
    _onBackground?.call(false);
    await windowManager.setSkipTaskbar(false);
    await _backgroundChannel.invokeMethod("leave");
  }

  /// Let this sub-window inhibit compositor shortcuts on Wayland while it has
  /// focus.
  Future<void> enableShortcutsInhibit() async {
    if (!isLinux) return;
    try {
      await _shortcutsInhibitChannel.invokeMethod("enable");
    } on MissingPluginException {
      // Builds without HAS_KEYBOARD_SHORTCUTS_INHIBIT register no channel.
    }
  }

  /// Put this window above the other ones without taking the keyboard focus.
  /// Windows keeps a window that only asks for focus behind the application
  /// the user works in.
  Future<void> raiseWindow() async {
    if (!isWindows) return;
    try {
      await _windowChannel.invokeMethod("raise");
    } catch (e) {
      debugPrint("Failed to raise the window: $e");
    }
  }

  /// Bump the position of the mouse cursor, if applicable
  Future<bool> bumpMouse({required int dx, required int dy}) async {
    // No debug output; this call is too chatty.

    bool? result = await _hostMethodChannel
      .invokeMethod("bumpMouse", {"dx": dx, "dy": dy});

    return result ?? false;
  }

  /// Change the theme of the system window
  Future<void> changeSystemWindowTheme(SystemWindowTheme theme) {
    assert(isMacOS);
    if (kDebugMode) {
      print(
          "[Window ${kWindowId ?? 'Main'}] change system window theme to ${theme.name}");
    }
    return _hostMethodChannel
        .invokeMethod("setWindowTheme", {"themeName": theme.name});
  }

  /// Terminate .app manually.
  Future<void> terminate() {
    assert(isMacOS);
    return _hostMethodChannel.invokeMethod("terminate");
  }
}
