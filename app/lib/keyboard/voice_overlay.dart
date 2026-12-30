import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/settings.dart';
import 'keyboard_controller.dart';

/// In-keyboard offline voice input overlay driven by Sherpa-ONNX streaming ASR.
class VoiceOverlayView extends StatefulWidget {
  final KeyboardController controller;

  const VoiceOverlayView(this.controller, {super.key});

  @override
  State<VoiceOverlayView> createState() => _VoiceOverlayViewState();
}

class _VoiceOverlayViewState extends State<VoiceOverlayView> with SingleTickerProviderStateMixin {
  late final AnimationController _phase;

  KeyboardController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _phase = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))
      ..repeat();
    unawaited(_bootstrap());
  }

  Future<void> _bootstrap() async {
    final status = await c.voiceService.refreshStatus();
    if (!mounted) return;
    if (status.permissionGranted && status.modelReady && !status.listening) {
      await c.voiceService.startListening(c.settings.voice);
    }
  }

  @override
  void dispose() {
    _phase.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = c.palette;
    final vs = c.voiceService;
    final status = vs.status;
    final listening = status.listening;
    final partial = vs.partialText;

    return Padding(
      key: const Key('voice_overlay_panel'),
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      child: Column(
        children: [
          if (!status.permissionGranted)
            Expanded(
              child: _buildGuidanceCard(
                icon: Icons.mic_off_rounded,
                title: '需要麦克风权限',
                subtitle: '离线语音仅在本地识别，不会上传任何音频数据。',
                actionLabel: '授予麦克风权限',
                actionKey: const Key('voice_request_permission_btn'),
                onAction: () => unawaited(vs.requestPermission()),
              ),
            )
          else if (!status.modelReady)
            Expanded(
              child: _buildGuidanceCard(
                icon: Icons.downloading_rounded,
                title: status.downloading ? '正在下载离线语音模型…' : '尚未安装 Sherpa-ONNX 离线语音模型',
                subtitle: status.downloading
                    ? '已完成 ${(status.downloadProgress * 100).round()}%（下载并解压约 85 MB）'
                    : (vs.lastError ?? '可一键下载，或将模型推送到 model/speech/ 目录。'),
                actionLabel: status.downloading ? null : '下载离线语音模型',
                actionKey: const Key('voice_download_model_btn'),
                progress: status.downloading ? status.downloadProgress : null,
                onAction: () => unawaited(vs.downloadModel()),
              ),
            )
          else ...[
            // Live streaming transcript area
            Expanded(
              flex: 4,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: p.keyBg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: p.keyShadow.withValues(alpha: 0.45)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: listening ? p.accent : p.hintText,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          listening ? '正在聆听…' : '语音已暂停',
                          style: TextStyle(
                            color: listening ? p.accent : p.hintText,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        if (partial.isNotEmpty)
                          GestureDetector(
                            key: const Key('voice_clear_text_btn'),
                            onTap: vs.clearPartialText,
                            child: Text(
                              '清空',
                              style: TextStyle(color: p.hintText, fontSize: 12),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Expanded(
                      child: SingleChildScrollView(
                        reverse: true,
                        child: Text(
                          partial.isNotEmpty
                              ? partial
                              : (vs.lastError ?? '请直接说话，识别结果将实时显示并支持一键上屏'),
                          style: TextStyle(
                            color: partial.isNotEmpty ? p.keyText : p.hintText,
                            fontSize: partial.isNotEmpty ? 15.5 : 13,
                            height: 1.3,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            // Real-time waveform / spectrum visualizer
            SizedBox(
              height: 44,
              width: double.infinity,
              child: AnimatedBuilder(
                animation: _phase,
                builder: (_, _) => CustomPaint(
                  painter: _VoiceVisualizerPainter(
                    style: c.settings.voice.visualStyle,
                    rms: listening ? vs.rms : 0.0,
                    bands: listening ? vs.bands : const [0, 0, 0, 0, 0, 0, 0, 0],
                    phase: _phase.value * 2 * math.pi,
                    color: p.accent,
                    idleColor: p.hintText.withValues(alpha: 0.35),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            // Action row: Cancel / Primary Mic Toggle / Commit & Close
            Row(
              children: [
                OutlinedButton(
                  key: const Key('voice_cancel_btn'),
                  onPressed: () {
                    c.editor.performHaptic();
                    c.cancelVoiceOverlay();
                  },
                  child: const Text('取消'),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    key: const Key('voice_toggle_listen_btn'),
                    style: FilledButton.styleFrom(
                      backgroundColor: listening ? p.accent : p.functionKeyBg,
                      foregroundColor: listening ? p.accentText : p.keyText,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                    onPressed: () {
                      c.editor.performHaptic();
                      if (listening) {
                        unawaited(vs.stopListening(commit: true));
                      } else {
                        unawaited(vs.startListening(c.settings.voice));
                      }
                    },
                    icon: Icon(listening ? Icons.stop_rounded : Icons.mic_rounded, size: 20),
                    label: Text(listening ? '说完上屏' : '继续说话'),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  key: const Key('voice_done_btn'),
                  onPressed: () {
                    c.editor.performHaptic();
                    c.finishVoiceOverlay();
                  },
                  child: const Text('完成'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildGuidanceCard({
    required IconData icon,
    required String title,
    required String subtitle,
    String? actionLabel,
    Key? actionKey,
    double? progress,
    VoidCallback? onAction,
  }) {
    final p = c.palette;
    return Center(
      child: SingleChildScrollView(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 340),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: p.keyBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: p.keyShadow.withValues(alpha: 0.45)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 28, color: p.accent),
              const SizedBox(height: 6),
              Text(
                title,
                style: TextStyle(color: p.keyText, fontSize: 14.5, fontWeight: FontWeight.w700),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: TextStyle(color: p.hintText, fontSize: 12),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              if (progress != null)
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progress.clamp(0.0, 1.0),
                    minHeight: 6,
                    color: p.accent,
                  ),
                )
              else if (actionLabel != null)
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton(
                      key: actionKey,
                      onPressed: onAction,
                      child: Text(actionLabel),
                    ),
                    OutlinedButton(
                      onPressed: c.cancelVoiceOverlay,
                      child: const Text('返回'),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VoiceVisualizerPainter extends CustomPainter {
  final VoiceVisualStyle style;
  final double rms;
  final List<double> bands;
  final double phase;
  final Color color;
  final Color idleColor;

  _VoiceVisualizerPainter({
    required this.style,
    required this.rms,
    required this.bands,
    required this.phase,
    required this.color,
    required this.idleColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final midY = size.height / 2;
    if (style == VoiceVisualStyle.spectrum) {
      const barCount = 16;
      final gap = 5.0;
      final barW = ((size.width - gap * (barCount - 1)) / barCount).clamp(3.0, 10.0);
      final totalW = barCount * barW + (barCount - 1) * gap;
      final startX = (size.width - totalW) / 2;
      final paint = Paint()..style = PaintingStyle.fill;
      for (var i = 0; i < barCount; i++) {
        final mirrorIdx = i < 8 ? 7 - i : i - 8;
        final bandVal = mirrorIdx < bands.length ? bands[mirrorIdx] : rms;
        final wave = 0.14 + 0.08 * math.sin(phase + i * 0.55);
        final amp = (bandVal > 0.02 ? (0.18 + bandVal * 0.82) : wave).clamp(0.1, 1.0);
        final h = math.max(5.0, size.height * amp);
        paint.color = bandVal > 0.02 ? color : idleColor;
        final rect = RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(startX + i * (barW + gap) + barW / 2, midY), width: barW, height: h),
          Radius.circular(barW / 2),
        );
        canvas.drawRRect(rect, paint);
      }
      return;
    }

    // Smooth dual-harmonic sine waveform driven by real-time RMS
    final paint = Paint()
      ..color = rms > 0.02 ? color : idleColor
      ..strokeWidth = 2.4
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final path = Path();
    final amp = (rms > 0.02 ? (0.25 + rms * 0.75) : 0.12) * (size.height * 0.42);
    for (var x = 0.0; x <= size.width; x += 3.0) {
      final norm = x / size.width;
      final env = math.sin(norm * math.pi);
      final y = midY +
          env *
              amp *
              (0.7 * math.sin(norm * 4 * math.pi + phase) +
                  0.3 * math.sin(norm * 8 * math.pi - phase * 1.6));
      if (x == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _VoiceVisualizerPainter old) => true;
}
