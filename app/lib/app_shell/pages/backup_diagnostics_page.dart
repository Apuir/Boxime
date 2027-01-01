import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/custom_theme.dart';
import '../../settings/section_backup.dart';
import '../../settings/log_buffer.dart';
import '../../settings/settings_store.dart';
import 'legal_page.dart';
import 'personal_words_page.dart';

class BackupDiagnosticsPage extends StatefulWidget {
  final BoximeSettingsStore store;

  const BackupDiagnosticsPage({super.key, required this.store});

  @override
  State<BackupDiagnosticsPage> createState() => _BackupDiagnosticsPageState();
}

class _BackupDiagnosticsPageState extends State<BackupDiagnosticsPage> {
  static const _documents = MethodChannel('com.boxime.ime/setup');
  bool _busy = false;

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _backup({required bool importing}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      SectionBackup? source;
      if (importing) {
        final raw = await _documents.invokeMethod<String>('readBackup');
        if (raw == null || !mounted) return;
        source = raw.length > 65536
            ? await compute(SectionBackup.decode, raw)
            : SectionBackup.decode(raw);
      }
      if (!mounted) return;
      final local = await BackupSnapshot.load(widget.store);
      if (!mounted) return;
      final choice = await _choose(local, source);
      if (choice == null || !mounted) return;
      if (source == null) {
        final raw = SectionBackup.encode(local, choice.parts);
        if (await _documents.invokeMethod<bool>('writeBackup', raw) == true) {
          _message('已导出 ${choice.parts.length} 项备份');
        }
        return;
      }
      final changes = source.changes(
        local,
        choice.parts,
        overwrite: choice.overwrite,
      );
      if (changes.isEmpty) {
        _message('没有需要更新的内容');
        return;
      }
      if (await BackupSnapshot.channel.invokeMethod<bool>(
            'restoreSections',
            changes,
          ) ==
          true) {
        _message('已恢复所选内容');
      } else {
        _message('未能确认恢复结果，请检查本机数据');
      }
    } on MissingPluginException {
      _message('请在安卓设备上使用系统文件选择器');
    } on PlatformException catch (error) {
      _message(switch (error.code) {
        'STALE' => '预览后本机数据有变化，请重新选择文件并确认',
        'RESTORE' => '恢复失败，已保留原有数据。请检查可用空间后重试',
        _ => '文件操作失败，请检查权限、空间和文件大小（上限 16 MB）',
      });
    } on FormatException catch (error) {
      _message(error.source == null ? error.message : '文件内容无效，请选择完整的备份文件');
    } catch (_) {
      _message('备份操作未完成，请检查数据后重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<({Set<BackupSection> parts, bool overwrite})?> _choose(
    BackupSnapshot local,
    SectionBackup? source,
  ) {
    final available = source?.sections ?? BackupSection.values.toSet();
    final selected = available.toSet();
    if (source == null) selected.remove(BackupSection.phrases);
    var overwrite = false;
    final settings = source?.settings ?? local.settings;
    final conflicts = {
      for (final part in available) part: source?.conflicts(part, local) ?? 0,
    };
    final theme = BuiltinThemePresets.labelFor(
      settings.selectedThemeId,
      settings.customThemes,
    );
    String detail(BackupSection part) {
      final count = conflicts[part]!;
      final conflictText = count == 0 ? '' : '，$count 个冲突';
      return switch (part) {
        BackupSection.settings =>
          source == null ? '输入习惯、工具栏、反馈和尺寸等' : '$count 组设置与本机不同',
        BackupSection.themes =>
          '$theme · ${settings.customThemes.length} 个自定义主题$conflictText',
        BackupSection.keys =>
          source == null
              ? '键盘布局、按键符号和侧栏'
              : count == 0
              ? '与本机相同'
              : '将替换本机键位和布局',
        BackupSection.phrases =>
          '${source?.phrases.length ?? local.phrases.length} 条$conflictText',
      };
    }

    return showDialog<({Set<BackupSection> parts, bool overwrite})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text(source == null ? '选择备份内容' : '恢复预览'),
          scrollable: true,
          content: SizedBox(
            width: double.maxFinite,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  source == null
                      ? '将导出明文 JSON 文件，请妥善保管。'
                      : '${source.version == 1 ? '旧版备份将自动迁移。' : ''}所选设置、主题选择和键位将覆盖本机对应项。常用语与自定义主题按标识合并。',
                ),
                for (final part in BackupSection.values)
                  if (available.contains(part))
                    CheckboxListTile(
                      key: ValueKey('backup_${part.name}'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(part.label),
                      subtitle: Text(detail(part)),
                      value: selected.contains(part),
                      onChanged: (v) => update(() {
                        if (v == true) {
                          selected.add(part);
                        } else {
                          selected.remove(part);
                        }
                      }),
                    ),
                if (selected.any(
                  (part) =>
                      (part == BackupSection.themes ||
                          part == BackupSection.phrases) &&
                      conflicts[part]! > 0,
                ))
                  SwitchListTile(
                    key: const Key('backup_overwrite'),
                    contentPadding: EdgeInsets.zero,
                    title: const Text('用备份覆盖冲突项'),
                    subtitle: const Text('关闭时保留本机同一标识的常用语和自定义主题'),
                    value: overwrite,
                    onChanged: (v) => update(() => overwrite = v),
                  ),
                Text(
                  '无痕、剪贴板和验证码偏好只保留在本机。备份不含剪贴板历史。',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const Key('backup_confirm'),
              onPressed: selected.isEmpty
                  ? null
                  : () => Navigator.pop(ctx, (
                      parts: selected,
                      overwrite: overwrite,
                    )),
              child: Text(source == null ? '选择保存位置' : '确认恢复'),
            ),
          ],
        ),
      ),
    );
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
                      title: const Text('导出备份'),
                      subtitle: const Text('设置、主题、键位映射和常用语'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _busy ? null : () => _backup(importing: false),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      key: const Key('backup_import_tile'),
                      leading: const Icon(Icons.download_outlined),
                      title: const Text('从文件恢复'),
                      subtitle: const Text('预览并选择要恢复的内容'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _busy ? null : () => _backup(importing: true),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(Icons.book_outlined),
                      title: const Text('个人词库'),
                      subtitle: const Text('从词库页菜单单独导入或导出词条和词频'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _busy
                          ? null
                          : () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => const PersonalWordsPage(),
                              ),
                            ),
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
                      await Clipboard.setData(
                        ClipboardData(
                          text: BoximeLogBuffer.instance.exportText(),
                        ),
                      );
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
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 11.5,
                                  ),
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
                        MaterialPageRoute<void>(
                          builder: (_) => const LegalNoticePage(),
                        ),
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
