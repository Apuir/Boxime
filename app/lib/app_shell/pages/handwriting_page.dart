import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/settings.dart';
import '../../settings/handwriting_service.dart';
import '../../settings/settings_store.dart';

class HandwritingSettingsPage extends StatefulWidget {
  final BoximeSettingsStore store;
  final BoximeHandwritingService service;

  const HandwritingSettingsPage({
    super.key,
    required this.store,
    required this.service,
  });

  @override
  State<HandwritingSettingsPage> createState() => _HandwritingSettingsPageState();
}

class _HandwritingSettingsPageState extends State<HandwritingSettingsPage> {
  static const _colorSwatches = <(String, int)>[
    ('跟随主题', 0),
    ('深蓝', 0xFF2563EB),
    ('墨黑', 0xFF1F2937),
    ('朱红', 0xFFDC2626),
    ('翠绿', 0xFF059669),
    ('绛紫', 0xFF7C3AED),
  ];

  @override
  void initState() {
    super.initState();
    unawaited(widget.service.refreshStatus());
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.store, widget.service]),
      builder: (context, _) {
        final hw = widget.store.settings.handwriting;
        final status = widget.service.status;
        final cs = Theme.of(context).colorScheme;

        void updateHw(HandwritingSettings Function(HandwritingSettings) fn) {
          widget.store.update((s) => s.copyWith(handwriting: fn(s.handwriting)));
        }

        return Scaffold(
          appBar: AppBar(title: const Text('手写输入设置')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              _SectionTitle('Google 中文手写识别模型'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            status.ready ? Icons.check_circle_rounded : Icons.cloud_download_outlined,
                            color: status.ready ? cs.primary : cs.onSurfaceVariant,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  status.ready
                                      ? '手写模型已就绪 (${_formatBytes(status.diskBytes)})'
                                      : status.downloading
                                          ? '正在下载…'
                                          : '未下载手写模型',
                                  style: const TextStyle(fontWeight: FontWeight.w700),
                                ),
                                if (status.error != null) ...[
                                  const SizedBox(height: 2),
                                  Text(
                                    status.error!,
                                    style: TextStyle(fontSize: 12, color: cs.error),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (status.downloading)
                        const LinearProgressIndicator()
                      else
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (!status.ready)
                              FilledButton.icon(
                                key: const Key('hw_settings_download_btn'),
                                onPressed: () => unawaited(widget.service.downloadModel()),
                                icon: const Icon(Icons.download_rounded, size: 18),
                                label: const Text('下载模型'),
                              ),
                            OutlinedButton.icon(
                              onPressed: () => unawaited(widget.service.refreshStatus()),
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('重新检测'),
                            ),
                            if (status.ready)
                              OutlinedButton.icon(
                                style: OutlinedButton.styleFrom(foregroundColor: cs.error),
                                onPressed: () => unawaited(widget.service.deleteModel()),
                                icon: const Icon(Icons.delete_outline_rounded, size: 18),
                                label: const Text('删除模型'),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _SectionTitle('笔迹与识别手感'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Text('笔迹粗细', style: TextStyle(fontWeight: FontWeight.w600)),
                          const Spacer(),
                          Text('${hw.strokeWidthDp.toStringAsFixed(1)} dp'),
                        ],
                      ),
                      Slider(
                        value: hw.strokeWidthDp,
                        min: 2.0,
                        max: 12.0,
                        divisions: 20,
                        onChanged: (v) => updateHw((c) => c.copyWith(strokeWidthDp: v)),
                      ),
                      const SizedBox(height: 6),
                      const Text('笔迹颜色', style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final (label, argb) in _colorSwatches)
                            ChoiceChip(
                              label: Text(label),
                              avatar: argb == 0
                                  ? null
                                  : CircleAvatar(backgroundColor: Color(argb), radius: 7),
                              selected: hw.strokeColorArgb == argb,
                              onSelected: (_) => updateHw((c) => c.copyWith(strokeColorArgb: argb)),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          const Text('抬笔识别延迟', style: TextStyle(fontWeight: FontWeight.w600)),
                          const Spacer(),
                          Text('${hw.recognitionDelayMs} ms'),
                        ],
                      ),
                      Slider(
                        value: hw.recognitionDelayMs.toDouble().clamp(200.0, 1500.0),
                        min: 200,
                        max: 1500,
                        divisions: 26,
                        onChanged: (v) =>
                            updateHw((c) => c.copyWith(recognitionDelayMs: v.round())),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('抬笔自动识别'),
                        value: hw.autoRecognize,
                        onChanged: (v) => updateHw((c) => c.copyWith(autoRecognize: v)),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('默认全屏手写'),
                        value: hw.fullScreenDefault,
                        onChanged: (v) => updateHw((c) => c.copyWith(fullScreenDefault: v)),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}
