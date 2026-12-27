import 'package:get/get.dart' show Obx;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/error_translator.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:provider/provider.dart';

String _qualityModeLabel(String? raw) {
  switch (raw) {
    case 'office':
      return '办公模式（文字清晰）';
    case 'low':
      return '流畅模式（低延迟）';
    case 'best':
      return '高清模式';
    case 'original':
      return '原画优先';
    case 'custom':
      return '自定义模式';
    case 'balanced':
    case 'smart':
    default:
      return '均衡模式（自动调节）';
  }
}

(String label, Color color) _rateConnection(int? delayMs, int? queueDepth) {
  if (delayMs == null) {
    return ('检测中', const Color(0xFF94A3B8));
  }
  if (delayMs <= 60 && (queueDepth ?? 0) < 3) {
    return ('优秀', const Color(0xFF16A34A));
  }
  if (delayMs <= 120 && (queueDepth ?? 0) < 6) {
    return ('良好', const Color(0xFF2563EB));
  }
  if (delayMs <= 220) {
    return ('一般', const Color(0xFFD97706));
  }
  return ('较差', const Color(0xFFDC2626));
}

List<String> _buildAdvice({
  required int? delayMs,
  required int? queueDepth,
  required int? droppedFrames,
  required String? transport,
}) {
  final tips = <String>[];
  if (delayMs != null && delayMs > 180) {
    tips.add('当前网络延迟较高，建议切换到「流畅模式」以提升鼠标和键盘跟手度。');
  }
  if (queueDepth != null && queueDepth >= 6) {
    tips.add('视频缓冲出现轻度积压，可适当降低目标帧率或画质以减少画面拖影。');
  }
  if (droppedFrames != null && droppedFrames >= 15) {
    tips.add('已检测到丢帧，若画面仍模糊可稍待静止后自动恢复，或点击「立即重连」刷新链路。');
  }
  if ((transport ?? '').contains('中转')) {
    tips.add('当前经由中转传输；如需更高带宽，请检查两端网络上传速率。');
  }
  if (tips.isEmpty) {
    tips.add(delayMs == null ? '正在等待网络采样。' : '当前未检测到明显的网络拥塞。');
  }
  return tips;
}

Future<void> showConnectionDiagnosticsDialog(
  BuildContext context,
  FFI ffi,
) async {
  ffi.dialogManager.show((setState, close, ctx) {
    return CustomAlertDialog(
      title: const Text('连接质量与诊断'),
      content: _ConnectionDiagnosticsBody(ffi: ffi, onClose: close),
      actions: const [],
      onCancel: close,
    );
  });
}

class _ConnectionDiagnosticsBody extends StatefulWidget {
  final FFI ffi;
  final VoidCallback onClose;

  const _ConnectionDiagnosticsBody({
    required this.ffi,
    required this.onClose,
  });

  @override
  State<_ConnectionDiagnosticsBody> createState() =>
      _ConnectionDiagnosticsBodyState();
}

class _ConnectionDiagnosticsBodyState
    extends State<_ConnectionDiagnosticsBody> {
  bool _showAdvanced = false;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final border = isDark ? const Color(0xFF2B313D) : MyTheme.line;
    final muted = isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B);
    final ffi = widget.ffi;
    final qm = ffi.qualityMonitorModel;

    return ChangeNotifierProvider.value(
      value: qm,
      child: Consumer<QualityMonitorModel>(
        builder: (context, model, _) {
          final d = model.data;
          final delayMs = int.tryParse(d.delay ?? '');
          final qDepth = int.tryParse(d.queueDepth ?? '');
          final dropped = int.tryParse(d.droppedFrames ?? '');
          final (rating, ratingColor) = _rateConnection(delayMs, qDepth);
          final display = ffi.ffiModel.pi.tryGetDisplayIfNotAllDisplay();
          final resolution = display != null
              ? '${display.width} × ${display.height}'
              : '多显示器';
          final transportText = d.transport?.isNotEmpty == true
              ? d.transport!
              : '暂不可用';
          final advice = _buildAdvice(
            delayMs: delayMs,
            queueDepth: qDepth,
            droppedFrames: dropped,
            transport: transportText,
          );

          Widget rowItem(String k, String v) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Text(k, style: TextStyle(fontSize: 12.5, color: muted)),
                    const Spacer(),
                    Text(
                      v,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              );

          return ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: ratingColor.withOpacity(isDark ? 0.14 : 0.08),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: ratingColor.withOpacity(0.32)),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.network_check_rounded,
                          color: ratingColor, size: 22),
                      const SizedBox(width: 10),
                      Text(
                        '连接质量：$rating',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: ratingColor,
                        ),
                      ),
                      const Spacer(),
                      Obx(() => Text(
                        ffi.ffiModel.connectionStage.value.label,
                        style: TextStyle(fontSize: 12, color: muted),
                      )),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                rowItem('网络延迟（非端到端）', delayMs != null ? '${delayMs}ms' : '暂不可用'),
                rowItem('接收帧率', d.fpsLabel.isEmpty ? '暂不可用' : d.fpsLabel),
                rowItem('实时网速', d.speed?.isNotEmpty == true ? d.speed! : '暂不可用'),
                rowItem('远程分辨率', resolution),
                rowItem('画质模式', _qualityModeLabel(d.qualityMode)),
                rowItem('连接方式', transportText),
                const SizedBox(height: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(6),
                  onTap: () => setState(() => _showAdvanced = !_showAdvanced),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Text(
                          _showAdvanced ? '收起高级指标' : '展开高级指标',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: isDark
                                ? const Color(0xFF60A5FA)
                                : MyTheme.accent,
                          ),
                        ),
                        Icon(
                          _showAdvanced
                              ? Icons.expand_less_rounded
                              : Icons.expand_more_rounded,
                          size: 16,
                          color: isDark
                              ? const Color(0xFF60A5FA)
                              : MyTheme.accent,
                        ),
                      ],
                    ),
                  ),
                ),
                if (_showAdvanced)
                  Container(
                    margin: const EdgeInsets.only(top: 4),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: isDark
                          ? const Color(0xFF1B1F27)
                          : const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: border),
                    ),
                    child: Column(
                      children: [
                        rowItem('编解码器',
                            d.codecFormat?.isNotEmpty == true ? d.codecFormat! : '暂不可用'),
                        rowItem('色度采样',
                            d.chroma?.isNotEmpty == true ? d.chroma! : '暂不可用'),
                        rowItem('编码耗时',
                            d.encodeMs?.isNotEmpty == true ? '${d.encodeMs}ms' : '暂不可用'),
                        rowItem('解码耗时',
                            d.decodeMs?.isNotEmpty == true ? '${d.decodeMs}ms' : '暂不可用'),
                        rowItem('解码帧率',
                            d.decodeFps?.isNotEmpty == true ? '${d.decodeFps} fps' : '暂不可用'),
                        rowItem('远端目标帧率',
                            d.serverFps?.isNotEmpty == true ? '${d.serverFps} fps' : '暂不可用'),
                        rowItem('视频队列深度', d.queueDepth ?? '暂不可用'),
                        rowItem('丢帧统计', d.droppedFrames ?? '暂不可用'),
                        rowItem('首帧耗时',
                            d.firstFrameMs?.isNotEmpty == true ? '${d.firstFrameMs}ms' : '暂不可用'),
                        rowItem('建连耗时',
                            d.connectMs?.isNotEmpty == true ? '${d.connectMs}ms' : '暂不可用'),
                        for (final (label, value) in d.connectSteps)
                          rowItem('　$label', '${value}ms'),
                        rowItem('首次显示画面',
                            d.firstRenderMs == null ? '暂不可用' : '${d.firstRenderMs}ms'),
                        rowItem('网络抖动',
                            d.jitterMs?.isNotEmpty == true ? '${d.jitterMs}ms' : '暂不可用'),
                        rowItem('目标码率',
                            d.targetBitrate?.isNotEmpty == true ? '${d.targetBitrate} kbps' : '暂不可用'),
                        rowItem('关键帧请求', d.keyframeRequests ?? '暂不可用'),
                        rowItem('重连次数', d.reconnectCount ?? '0'),
                      ],
                    ),
                  ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: isDark
                        ? const Color(0xFF172033)
                        : const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('建议',
                          style: TextStyle(
                              fontSize: 12, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 4),
                      ...advice.map((tip) => Text(
                            '• $tip',
                            style: const TextStyle(fontSize: 12, height: 1.45),
                          )),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    TextButton.icon(
                      onPressed: () async {
                        await bind.sessionToggleOption(
                          sessionId: ffi.sessionId,
                          value: 'show-quality-monitor',
                        );
                        await model.checkShowQualityMonitor(ffi.sessionId);
                      },
                      icon: Icon(
                        model.show
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        size: 15,
                      ),
                      label: Text(model.show ? '隐藏悬浮窗' : '显示悬浮窗',
                          style: const TextStyle(fontSize: 12)),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        dialogButton(
                          '复制诊断',
                          isOutline: true,
                          onPressed: () {
                            final summary =
                                ErrorTranslator.buildDiagnosticInfo(
                              title: 'ConnectionDiagnostics',
                              rawError: ffi.ffiModel.stageReason.value.isEmpty
                                  ? '无'
                                  : ffi.ffiModel.stageReason.value,
                              details: [
                                '状态: ${ffi.ffiModel.connectionStage.value.label}',
                                '画质模式: ${_qualityModeLabel(d.qualityMode)}',
                                '分辨率: $resolution',
                                ...d.reportLines,
                              ],
                              peerId: ffi.id,
                              transport: transportText,
                              platform: ffi.ffiModel.pi.platform.isNotEmpty
                                  ? ffi.ffiModel.pi.platform
                                  : '未知',
                              appVersion: ffi.version,
                            );
                            Clipboard.setData(ClipboardData(text: summary));
                            showToast('已复制脱敏诊断信息');
                          },
                        ),
                        const SizedBox(width: 6),
                        dialogButton(
                          '立即重连',
                          isOutline: true,
                          onPressed: () {
                            widget.onClose();
                            ffi.ffiModel.reconnect(
                                ffi.dialogManager, ffi.sessionId, false);
                          },
                        ),
                        const SizedBox(width: 6),
                        dialogButton('关闭', onPressed: widget.onClose),
                      ],
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
