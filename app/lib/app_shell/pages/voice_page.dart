import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/settings.dart';
import '../../settings/settings_store.dart';
import '../../settings/voice_service.dart';

class VoiceSettingsPage extends StatefulWidget {
  final BoximeSettingsStore store;
  final BoximeVoiceService service;

  const VoiceSettingsPage({super.key, required this.store, required this.service});

  @override
  State<VoiceSettingsPage> createState() => _VoiceSettingsPageState();
}

class _VoiceSettingsPageState extends State<VoiceSettingsPage> {
  static const _setupChannel = MethodChannel('com.boxime.ime/setup');

  @override
  void initState() {
    super.initState();
    unawaited(widget.service.refreshStatus());
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KiB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
  }

  Future<void> _requestMicPermission() async {
    try {
      await _setupChannel.invokeMethod<bool>('requestAudioPermission');
    } on MissingPluginException {
      await widget.service.requestPermission();
    } on PlatformException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('请在系统设置中授予麦克风权限')));
    }
    await widget.service.refreshStatus();
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除离线语音模型？'),
        content: const Text('仅删除由 Boxime 安装的语音模型，保留本地压缩包和手动放置的文件。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text('删除')),
        ],
      ),
    );
    if (confirmed == true && mounted) await widget.service.deleteModel();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.store, widget.service]),
      builder: (context, _) {
        final v = widget.store.settings.voice;
        final status = widget.service.status;
        final cs = Theme.of(context).colorScheme;

        void updateVoice(VoiceSettings Function(VoiceSettings) fn) {
          widget.store.update((s) => s.copyWith(voice: fn(s.voice)));
        }

        return Scaffold(
          appBar: AppBar(title: const Text('离线语音输入设置')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              _Title('麦克风与中英双语模型'),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: Icon(
                        status.permissionGranted ? Icons.mic_rounded : Icons.mic_off_rounded,
                        color: status.permissionGranted ? cs.primary : cs.error,
                      ),
                      title: Text(status.permissionGranted ? '麦克风已授权' : '未授予麦克风权限'),
                      trailing: status.permissionGranted
                          ? null
                          : FilledButton.tonal(
                              onPressed: _requestMicPermission,
                              child: const Text('授权'),
                            ),
                    ),
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            status.downloading
                                ? '正在处理模型 ${(status.downloadProgress * 100).round()}%…'
                                : status.modelReady
                                ? '${status.managed ? '已校验安装包' : '已发现手动安装的模型'}（${_formatBytes(status.diskBytes)}）'
                                : '未安装离线语音模型',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          if (!status.downloading && !status.managed) ...[
                            const SizedBox(height: 8),
                            const Text(
                              '下载约 488 MiB，安装时需至少 700 MiB 可用空间。也可在其他设备下载 Sherpa-ONNX 官方包，复制到手机后导入。',
                            ),
                            const SizedBox(height: 6),
                            TextButton.icon(
                              icon: const Icon(Icons.copy_rounded, size: 16),
                              label: const Text('复制官方包下载地址'),
                              onPressed: () async {
                                await Clipboard.setData(
                                  const ClipboardData(
                                    text:
                                        'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-streaming-zipformer-bilingual-zh-en-2023-02-20.tar.bz2',
                                  ),
                                );
                                if (context.mounted)
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('已复制 Sherpa-ONNX 官方下载地址')),
                                  );
                              },
                            ),
                          ],
                          if (widget.service.lastError != null || status.modelDir.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              widget.service.lastError ?? status.modelDir,
                              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                            ),
                          ],
                          const SizedBox(height: 12),
                          if (status.downloading)
                            LinearProgressIndicator(value: status.downloadProgress.clamp(0.0, 1.0))
                          else
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                if (!status.managed)
                                  FilledButton.icon(
                                    key: const Key('voice_settings_download_btn'),
                                    onPressed: () => unawaited(widget.service.downloadModel()),
                                    icon: const Icon(Icons.download_rounded, size: 18),
                                    label: const Text('下载离线模型'),
                                  ),
                                OutlinedButton.icon(
                                  key: const Key('voice_settings_import_btn'),
                                  onPressed: widget.service.importModel,
                                  icon: const Icon(Icons.folder_open_rounded, size: 18),
                                  label: const Text('导入本地包'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: () => unawaited(widget.service.refreshStatus()),
                                  icon: const Icon(Icons.refresh_rounded, size: 18),
                                  label: const Text('重新检测'),
                                ),
                                if (status.managed)
                                  OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(foregroundColor: cs.error),
                                    onPressed: _delete,
                                    icon: const Icon(Icons.delete_outline_rounded, size: 18),
                                    label: const Text('删除模型'),
                                  ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _Title('识别行为与声波样式'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('声波样式', style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 8),
                      SegmentedButton<VoiceVisualStyle>(
                        segments: [
                          for (final style in VoiceVisualStyle.values)
                            ButtonSegment(value: style, label: Text(style.label)),
                        ],
                        selected: {v.visualStyle},
                        onSelectionChanged: (s) =>
                            updateVoice((c) => c.copyWith(visualStyle: s.first)),
                      ),
                      const SizedBox(height: 12),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('自动标点'),
                        value: v.autoPunctuation,
                        onChanged: (val) => updateVoice((c) => c.copyWith(autoPunctuation: val)),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('静音自动停止'),
                        subtitle: const Text('关闭后可连续说话。语音面板中按住麦克风说话，松开上屏，上滑取消。'),
                        value: v.autoStopOnSilence,
                        onChanged: (val) => updateVoice((c) => c.copyWith(autoStopOnSilence: val)),
                      ),
                      Row(
                        children: [
                          const Text('静音超时', style: TextStyle(fontWeight: FontWeight.w600)),
                          const Spacer(),
                          Text('${(v.silenceTimeoutMs / 1000).toStringAsFixed(1)} 秒'),
                        ],
                      ),
                      Slider(
                        value: v.silenceTimeoutMs.toDouble().clamp(1500.0, 6000.0),
                        min: 1500,
                        max: 6000,
                        divisions: 9,
                        onChanged: v.autoStopOnSilence
                            ? (val) => updateVoice((c) => c.copyWith(silenceTimeoutMs: val.round()))
                            : null,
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

class _Title extends StatelessWidget {
  final String text;
  const _Title(this.text);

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
