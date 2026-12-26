/// Translates technical connection errors into friendly Chinese messages,
/// troubleshooting steps, and sanitized diagnostic summaries for olbel Desk.
class FriendlyConnectionError {
  final String title;
  final String message;
  final List<String> suggestions;
  final String rawError;
  final String diagnosticSummary;
  final bool retryable;

  const FriendlyConnectionError({
    required this.title,
    required this.message,
    required this.suggestions,
    required this.rawError,
    required this.diagnosticSummary,
    required this.retryable,
  });
}

class ErrorTranslator {
  ErrorTranslator._();

  static FriendlyConnectionError translateConnectionError({
    required String title,
    required String text,
    String peerId = '',
    String transport = '未知',
    String appVersion = '',
    String platform = '未知',
  }) {
    final lowerTitle = title.toLowerCase();
    final lower = text.toLowerCase();
    final raw = text.trim().isEmpty ? title.trim() : text.trim();

    String outTitle = '连接异常';
    String outMsg = text.isEmpty ? '连接遇到未知问题，请稍后重试。' : text;
    List<String> tips = const [
      '请检查本机与对方电脑的网络连接是否正常。',
      '点击“复制诊断信息”并发送给管理员协助排查。',
    ];
    bool retryable = true;

    if (lowerTitle.contains('login error') &&
        (lower.contains('wrong password') || lower.contains('re-input'))) {
      outTitle = '密码错误';
      outMsg = '密码错误，请重新输入对方的临时密码或固定密码。';
      tips = const [
        '核对对方界面上显示的最新临时密码（临时密码可随时刷新）。',
        '注意区分大小写及前后多余空格。',
      ];
      retryable = false;
    } else if (lower.contains('wrong password') ||
        lower.contains('re-input-password')) {
      outTitle = '密码错误';
      outMsg = '密码错误，请重新输入。';
      tips = const [
        '请向对方确认最新的临时密码或固定密码。',
      ];
      retryable = false;
    } else if (lower.contains('offline')) {
      outTitle = '对方设备离线';
      outMsg = '对方设备暂时离线，请确认对方已开机并打开 olbel Desk。';
      tips = const [
        '确认对方电脑没有休眠、关机或断网。',
        '确认对方 olbel Desk 显示“已就绪”状态。',
      ];
      retryable = false;
    } else if (lower.contains('not exist')) {
      outTitle = '设备 ID 不存在';
      outMsg = '未找到该设备 ID，请检查输入的数字是否正确。';
      tips = const [
        '核对对方首页显示的 9 位设备 ID，避免漏输或误输。',
        '确认对方客户端与本机连接到同一自建服务。',
      ];
      retryable = false;
    } else if (lower.contains('manually') ||
        lower.contains('not allowed') ||
        lower.contains('rejected') ||
        lower.contains('incoming only') ||
        lower.contains('restricted')) {
      outTitle = '连接已结束';
      outMsg = lower.contains('manually')
          ? '对方已主动断开本次连接。'
          : '对方已拒绝或暂不允许本次连接。';
      tips = const [
        '如需继续远程协助，请先联系对方确认。',
        '若对方开启了访问限制，请让对方检查安全设置。',
      ];
      retryable = false;
    } else if (lower.contains('mismatch') ||
        lower.contains('key mismatch')) {
      outTitle = '安全密钥不匹配';
      outMsg = '与服务器的加密公钥不匹配，无法建立安全连接。';
      tips = const [
        '请确认本机与对方安装的是同一版本、同一服务端签发的 olbel Desk。',
        '请联系管理员检查客户端版本和服务器公钥配置。',
      ];
      retryable = false;
    } else if (lower.contains('screen recording') ||
        lower.contains('config_screen')) {
      outTitle = '缺少屏幕录制权限';
      outMsg = '对方尚未开启屏幕录制权限，暂时无法查看画面。';
      tips = const [
        '请在对方电脑打开「系统设置 → 隐私与安全性 → 屏幕录制」。',
        '勾选 olbel Desk 后重启客户端重试。',
      ];
      retryable = false;
    } else if (lower.contains('accessibility') ||
        lower.contains('config_acc')) {
      outTitle = '缺少辅助功能权限';
      outMsg = '对方尚未开启辅助功能权限，暂时无法操作鼠标和键盘。';
      tips = const [
        '请在对方电脑打开「系统设置 → 隐私与安全性 → 辅助功能」。',
        '勾选 olbel Desk 后重试。',
      ];
      retryable = false;
    } else if (lower.contains('401') ||
        lower.contains('403') ||
        lower.contains('404') ||
        lower.contains('tls') ||
        lower.contains('certificate')) {
      outTitle = '中转服务器暂时无法连接';
      outMsg = '安全通道握手失败或服务拒绝访问（HTTPS/WSS 443）。';
      tips = const [
        '检查本机系统时间是否准确（时间偏差会导致 TLS 证书校验失败）。',
        '检查网络是否开启了拦截 HTTPS 流量的代理或防火墙。',
      ];
      retryable = false;
    } else if (lower.contains('websocket') ||
        lower.contains('relay') ||
        lower.contains('connection refused') ||
        lower.contains('dns') ||
        lower.contains('resolve') ||
        lower.contains('failed to connect')) {
      outTitle = '中转服务器暂时无法连接';
      outMsg = '中转服务器暂时无法连接，请检查网络或稍后重试。';
      tips = const [
        '尝试访问其他网页，确认本机 443 端口网络正常。',
        '如处于公司或校园网，请确认未屏蔽 WebSocket 连接。',
      ];
      retryable = true;
    } else if (lower.contains('reset by the peer') ||
        lower.contains('timeout') ||
        lower.contains('deadline has elapsed') ||
        lower.contains('broken pipe') ||
        lower.contains('10054') ||
        lower.contains('104')) {
      outTitle = '网络连接中断';
      outMsg = '网络连接中断，正在尝试重新连接。';
      tips = const [
        '检查双方 Wi-Fi 或网线是否出现波动。',
        '若对方电脑刚重启或切换网络，稍等片刻后重试。',
      ];
      retryable = true;
    }

    final diag = buildDiagnosticInfo(
      title: title,
      rawError: raw,
      peerId: peerId,
      transport: transport,
      appVersion: appVersion,
      platform: platform,
    );

    return FriendlyConnectionError(
      title: outTitle,
      message: outMsg,
      suggestions: tips,
      rawError: raw,
      diagnosticSummary: diag,
      retryable: retryable,
    );
  }

  /// Removes what identifies a person, a computer or a server: addresses, host names, device IDs,
  /// keys, home directories.
  static String redact(String text, {String peerId = ''}) {
    if (peerId.isNotEmpty) text = text.replaceAll(peerId, '<设备>');
    return text
        .replaceAll(RegExp(r'(?:https?|wss?)://\S+'), '<地址>')
        .replaceAll(RegExp(r'\b\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?\b'), '<地址>')
        .replaceAll(
            RegExp(r'(?<![\w:])(?:[0-9a-fA-F]{0,4}:){2,}[0-9a-fA-F]{0,4}'), '<地址>')
        .replaceAll(
            RegExp(r'\b(?:[a-zA-Z0-9-]+\.)+[a-zA-Z]{2,}(?::\d+)?\b'), '<地址>')
        .replaceAll(RegExp(r'(/Users|/home)/[^/\s]+'), '/<用户>')
        .replaceAll(RegExp(r'\\Users\\[^\\\s]+'), r'\Users\<用户>')
        .replaceAll(RegExp(r'\b\d(?:[ \d]{7,})\d\b'), '<设备>')
        .replaceAll(RegExp(r'\b[A-Za-z0-9+/_-]{32,}={0,2}'), '<密钥>');
  }

  /// Builds a sanitized diagnostic summary without passwords, tokens, keys, device IDs or addresses.
  static String buildDiagnosticInfo({
    required String title,
    required String rawError,
    String peerId = '',
    String transport = '未知',
    String appVersion = '',
    String platform = '未知',
    DateTime? timestamp,
    List<String> details = const [],
  }) {
    final ts = (timestamp ?? DateTime.now()).toUtc().toIso8601String();
    final versionLine = appVersion.isEmpty ? 'olbel Desk' : 'olbel Desk $appVersion';
    return [
      '=== olbel Desk 诊断信息 ===',
      '时间: $ts',
      '版本: $versionLine',
      '平台: $platform',
      '链路: $transport',
      '错误类型: $title',
      '原始信息: ${redact(rawError, peerId: peerId)}',
      ...details,
    ].join('\n');
  }
}
