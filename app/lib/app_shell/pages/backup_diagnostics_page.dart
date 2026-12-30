import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/settings.dart';
import '../../settings/log_buffer.dart';
import '../../settings/settings_store.dart';
import 'legal_page.dart';

class BackupDiagnosticsPage extends StatefulWidget {
  final BoximeSettingsStore store;

  const BackupDiagnosticsPage({super.key, required this.store});

  @override
  State<BackupDiagnosticsPage> createState() => _BackupDiagnosticsPageState();
}

class _BackupDiagnosticsPageState extends State<BackupDiagnosticsPage> {
  Future<void> _exportBackup() async {
    final jsonText = SettingsBackupCodec.exportJson(widget.store.settings);
    await Clipboard.setData(ClipboardData(text: jsonText));
    BoximeLogBuffer.instance.log('Backup', 'exported ${jsonText.length} bytes');
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('已复制设置备份 JSON'),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: SelectableText(
              jsonText,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5),
            ),
          ),
        ),
        actions: [
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('知道了')),
        ],
      ),
    );
  }

  Future<void> _importBackup() async {
    final ctrl = TextEditingController();
    final clip = await Clipboard.getData(Clipboard.kTextPlain);
    if (clip?.text != null && clip!.text!.contains(SettingsBackupCodec.formatTag)) {
      ctrl.text = clip.text!;
    }
    if (!mounted) {
      ctrl.dispose();
      return;
    }

    String? errorText;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('导入设置备份 JSON'),
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  key: const Key('backup_import_field'),
                  controller: ctrl,
                  minLines: 6,
                  maxLines: 10,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  decoration: InputDecoration(
                    hintText: '粘贴导出的 boxime-settings JSON',
                    errorText: errorText,
                    border: const OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () {
                final parsed = SettingsBackupCodec.parseAndValidate(ctrl.text);
                if (parsed.settings == null) {
                  setDialogState(() => errorText = parsed.error ?? '校验失败');
                  return;
                }
                widget.store.update((_) => parsed.settings!, persistImmediately: true);
                BoximeLogBuffer.instance.log('Backup', 'imported settings successfully');
                Navigator.pop(ctx);
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('设置已导入并实时同步至系统键盘')),
                );
              },
              child: const Text('校验并导入'),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: BoximeLogBuffer.instance,
      builder: (context, _) {
        final logs = BoximeLogBuffer.instance.entries;
        return Scaffold(
          appBar: AppBar(title: const Text('备份分享、日志与关于')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              _Title('备份与恢复'),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      key: const Key('backup_export_tile'),
                      leading: const Icon(Icons.upload_file_outlined),
                      title: const Text('导出设置'),
                      trailing: const Icon(Icons.copy_rounded, size: 19),
                      onTap: _exportBackup,
                    ),
                    const Divider(height: 1),
                    ListTile(
                      key: const Key('backup_import_tile'),
                      leading: const Icon(Icons.download_outlined),
                      title: const Text('导入设置'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _importBackup,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(child: _Title('运行诊断日志 (${logs.length})')),
                  TextButton(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: BoximeLogBuffer.instance.exportText()));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已复制诊断日志')),
                        );
                      }
                    },
                    child: const Text('复制'),
                  ),
                  TextButton(
                    onPressed: BoximeLogBuffer.instance.clear,
                    child: const Text('清空'),
                  ),
                ],
              ),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: logs.isEmpty
                      ? const Text('暂无诊断事件记录')
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final entry in logs.reversed.take(30))
                              Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Text(
                                  entry.formatLine(),
                                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5),
                                ),
                              ),
                          ],
                        ),
                ),
              ),
              const SizedBox(height: 16),
              _Title('关于'),
              Card(
                child: Column(
                  children: [
                    const ListTile(
                      leading: Icon(Icons.keyboard_alt_outlined),
                      title: Text('纸箱输入法'),
                      subtitle: Text('Boxime'),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      key: const Key('legal_notice_tile'),
                      leading: const Icon(Icons.privacy_tip_outlined),
                      title: const Text('隐私与许可说明'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(builder: (_) => const LegalNoticePage()),
                      ),
                    ),
                  ],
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
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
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
