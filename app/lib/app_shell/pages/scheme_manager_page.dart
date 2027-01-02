import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ffi/boxime_ffi.dart';
import '../../settings/scheme_store.dart';

class SchemeManagerPage extends StatefulWidget {
  final BoximeSchemeStore schemeStore;

  const SchemeManagerPage({
    super.key,
    required this.schemeStore,
  });

  @override
  State<SchemeManagerPage> createState() => _SchemeManagerPageState();
}

class _SchemeManagerPageState extends State<SchemeManagerPage> {
  String _currentRelDir = '';
  List<SchemeFileEntry> _files = const [];
  bool _loadingFiles = false;
  int _listing = 0;
  bool _busy = false;
  String? _busyMessage;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshAll());
  }

  Future<void> _refreshAll() async {
    await widget.schemeStore.refresh();
    await _loadDir(_currentRelDir);
  }

  Future<void> _loadDir(String relPath) async {
    if (!mounted) return;
    final request = ++_listing;
    setState(() {
      _currentRelDir = relPath;
      _loadingFiles = true;
    });
    try {
      final list = await widget.schemeStore.listFiles(relPath);
      if (!mounted || request != _listing) return;
      setState(() {
        _files = list;
        _loadingFiles = false;
      });
    } catch (_) {
      if (!mounted || request != _listing) return;
      setState(() => _loadingFiles = false);
    }
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _openInFileManager() async {
    final ok = await widget.schemeStore.openInFileManager();
    if (!ok) {
      final dir = widget.schemeStore.status.rootDir;
      if (dir.isNotEmpty) {
        await Clipboard.setData(ClipboardData(text: dir));
        _snack('已复制目录路径');
      } else {
        _snack('无法打开目录');
      }
    }
  }

  Future<void> _import({bool folder = false}) async {
    setState(() {
      _busy = true;
      _busyMessage = '正在导入…';
    });
    try {
      final store = widget.schemeStore;
      final res = await (folder ? store.importFolder() : store.importFile());
      if (res['cancelled'] == true) return;
      final count = (res['importedFiles'] as num?)?.toInt() ?? 0;
      if (res['ok'] == true && count > 0) {
        await _loadDir('');
        final activated = res['path']?.toString().toLowerCase().endsWith('.bxlex') == true;
        _snack(activated ? '已导入并选用词库' : '已导入 $count 个文件，请部署所需方案');
      } else {
        _snack('导入失败，${res['error'] ?? '没有可用文件'}');
      }
    } on PlatformException catch (e) {
      _snack(e.message ?? '导入失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool?> _confirmBackup(SchemeBackupPreview preview, bool starter) {
    var overwrite = false;
    return showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, change) {
          final selected = preview.added + (overwrite ? preview.conflicts : 0);
          return AlertDialog(
            scrollable: true,
            title: Text(starter ? '恢复初始方案文件' : '恢复方案备份'),
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('共 ${preview.count} 个文件，${_formatBytes(preview.bytes)}'),
                Text('新增 ${preview.added} 个，同名且内容不同 ${preview.conflicts} 个。'),
                if (preview.conflicts > 0) ...[
                  const SizedBox(height: 12),
                  for (final path in preview.examples)
                    Text(path, style: Theme.of(context).textTheme.bodySmall),
                  if (preview.conflicts > preview.examples.length)
                    Text('另有 ${preview.conflicts - preview.examples.length} 个同名文件'),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: const Text('覆盖同名文件'),
                    value: overwrite,
                    onChanged: (value) => change(() => overwrite = value == true),
                  ),
                ],
                const SizedBox(height: 8),
                const Text('默认保留本机文件。恢复后需重新部署方案。'),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
              FilledButton(
                onPressed: selected > 0 ? () => Navigator.pop(context, overwrite) : null,
                child: Text(selected > 0 ? '恢复 $selected 个文件' : '无可恢复项'),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _backup({required bool restore, bool starter = false}) async {
    if (_busy) return;
    final store = widget.schemeStore;
    setState(() {
      _busy = true;
      _busyMessage = starter ? '正在比对初始文件…' : restore ? '正在校验方案备份…' : '正在导出方案文件…';
    });
    try {
      if (!restore) {
        final count = await store.exportBackup();
        if (count != null) _snack('已备份 $count 个方案文件');
        return;
      }
      final preview = await store.previewBackup(starter: starter);
      if (preview == null) return;
      if (mounted) setState(() => _busyMessage = null);
      final overwrite = mounted ? await _confirmBackup(preview, starter) : null;
      if (mounted && overwrite != null) setState(() => _busyMessage = '正在恢复方案文件…');
      final count = await store.finishBackup(preview, overwrite);
      if (overwrite == null || !mounted) return;
      _snack(count > 0 ? '已恢复 $count 个文件，请重新部署方案' : '本机文件未更改');
      await _refreshAll();
    } on PlatformException catch (e) {
      _snack(e.message ?? '方案文件操作失败');
    } on MissingPluginException {
      _snack('请在 Android 设置应用中操作');
    } on StateError catch (e) {
      _snack(e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deploy({
    String? schemeId,
    String? schemaId,
    String? schemeName,
    String? outPath,
  }) async {
    final status = widget.schemeStore.status;
    if (status.rootDir.isEmpty) {
      _snack('无可用目录');
      return;
    }
    final targetOut = (outPath != null && outPath.isNotEmpty)
        ? outPath
        : status.compiledOutPath;
    final resolvedSchemaId = (schemaId != null && schemaId.isNotEmpty)
        ? schemaId
        : (status.defaultSchemaId.isNotEmpty ? status.defaultSchemaId : null);
    final resolvedSchemeId = schemeId ??
        (resolvedSchemaId != null ? 'schema:$resolvedSchemaId' : 'user');
    final resolvedName = schemeName ??
        (status.defaultSchemaName.isNotEmpty ? status.defaultSchemaName : status.activeSchemeName);
    if (targetOut.isEmpty) {
      _snack('无输出路径');
      return;
    }
    setState(() {
      _busy = true;
      _busyMessage = '正在部署…';
    });
    try {
      if (status.dictYamlCount > 0) {
        final res = await NativeBoximeBridge.compileLexiconDirAsync(
          status.rootDir,
          targetOut,
          schemaId: resolvedSchemaId,
        );
        if (res['ok'] == true) {
          final entries = (res['entries'] as num?)?.toInt() ?? 0;
          await widget.schemeStore.activateScheme(
            id: resolvedSchemeId,
            name: resolvedName,
            lexiconPath: targetOut,
          );
          await _loadDir(_currentRelDir);
          _snack('部署完成 ($entries 条)');
        } else {
          _snack('部署失败：${res['error'] ?? ''}');
        }
      } else {
        _snack('找不到可编译词典，请先导入方案文件');
      }
    } on PlatformException catch (e) {
      _snack(e.message ?? '部署失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _activateScheme(SchemeItem item) async {
    if (item.kind == 'bxlex') {
      await widget.schemeStore.activateScheme(
        id: item.id,
        name: item.name,
        lexiconPath: item.path,
      );
      _snack('已切换至 ${item.name}');
      return;
    }
    await _deploy(
      schemeId: item.id,
      schemaId: item.schemaId.isEmpty ? null : item.schemaId,
      schemeName: item.name,
      outPath: item.compiledPath,
    );
  }

  Future<void> _createNewFile() async {
    final nameCtrl = TextEditingController(text: 'default.custom.yaml');
    final createdName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建文件'),
        content: TextField(
          controller: nameCtrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '文件名',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, nameCtrl.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    nameCtrl.dispose();
    if (createdName == null || createdName.isEmpty) return;
    final rel = _currentRelDir.isEmpty ? createdName : '$_currentRelDir/$createdName';
    if (createdName.contains('/') || createdName.contains('\\') ||
        _files.any((file) => file.name == createdName) || !_isEditableText(createdName)) {
      _snack('请选择未使用的文本文件名');
      return;
    }
    if (!await widget.schemeStore.writeFile(rel, '')) {
      _snack('创建失败');
      return;
    }
    await _loadDir(_currentRelDir);
    if (mounted) {
      await _openTextEditor(rel, createdName);
    }
  }

  Future<void> _openTextEditor(String relPath, String displayName) async {
    try {
      final initial = await widget.schemeStore.readFile(relPath);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => _SchemeFileEditorPage(
            schemeStore: widget.schemeStore,
            relativePath: relPath,
            displayName: displayName,
            initialContent: initial,
          ),
        ),
      );
      await _refreshAll();
    } catch (e) {
      _snack('无法打开：$e');
    }
  }

  Future<void> _confirmDelete(SchemeFileEntry entry) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('删除 ${entry.name}？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok == true) {
      final deleted = await widget.schemeStore.deleteFile(entry.relativePath);
      if (!deleted) {
        _snack('删除失败');
      } else if (entry.name.toLowerCase().endsWith('.boxime.tsv')) {
        _snack('词包文件已删除，请重新部署方案');
      }
      await _loadDir(_currentRelDir);
    }
  }

  bool _isEditableText(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.yaml') ||
        lower.endsWith('.yml') ||
        lower.endsWith('.txt') ||
        lower.endsWith('.boxime.tsv') ||
        lower.endsWith('.dict') ||
        lower.endsWith('.json') ||
        lower.endsWith('.lua') ||
        lower.endsWith('.conf') ||
        lower.endsWith('.ini') ||
        lower.endsWith('.md');
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: widget.schemeStore,
      builder: (context, _) {
        final status = widget.schemeStore.status;
        return Scaffold(
          appBar: AppBar(
            title: const Text('Rime 方案管理'),
            actions: [
              IconButton(
                tooltip: '刷新',
                onPressed: _busy ? null : _refreshAll,
                icon: const Icon(Icons.refresh_rounded),
              ),
            ],
          ),
          body: Stack(
            children: [
              ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                children: [
                  Card(
                    color: cs.primaryContainer.withValues(alpha: 0.5),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            status.activeSchemeName,
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                          ),
                          const SizedBox(height: 6),
                          const Text('部署会编译拼音词典和词包。当前安卓版本不执行 Rime 脚本和插件。'),
                          if (status.rootDir.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              status.rootDir,
                              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                            ),
                          ],
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.icon(
                                key: const Key('scheme_open_file_manager_btn'),
                                onPressed: _busy ? null : _openInFileManager,
                                icon: const Icon(Icons.folder_open_rounded, size: 18),
                                label: const Text('文件管理器'),
                              ),
                              FilledButton.tonalIcon(
                                key: const Key('scheme_compile_deploy_btn'),
                                onPressed: _busy ? null : () => _deploy(),
                                icon: const Icon(Icons.build_circle_outlined, size: 18),
                                label: const Text('部署'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  _SectionHeader('导入与维护'),
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      children: [
                        ListTile(
                          leading: const Icon(Icons.archive_outlined),
                          title: const Text('导入文件 / 压缩包'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          subtitle: const Text('支持词典和 .boxime.tsv 词包。部署后生效。'),
                          onTap: _busy ? null : () => _import(),
                        ),
                        const Divider(height: 1, indent: 56),
                        ListTile(
                          leading: const Icon(Icons.drive_folder_upload_outlined),
                          title: const Text('导入目录'),
                          trailing: const Icon(Icons.chevron_right_rounded),
                          onTap: _busy ? null : () => _import(folder: true),
                        ),
                        const Divider(height: 1, indent: 56),
                        ListTile(
                          leading: const Icon(Icons.folder_zip_outlined),
                          title: const Text('备份方案文件'),
                          subtitle: const Text('导出未加密 ZIP，含自定义词典、词包和配置，不含学习库和编译词库。'),
                          onTap: _busy ? null : () => _backup(restore: false),
                        ),
                        const Divider(height: 1, indent: 56),
                        ListTile(
                          leading: const Icon(Icons.settings_backup_restore_rounded),
                          title: const Text('恢复方案备份'),
                          subtitle: const Text('选择本页导出的 ZIP，预览新增和冲突文件。'),
                          onTap: _busy ? null : () => _backup(restore: true),
                        ),
                        const Divider(height: 1, indent: 56),
                        ListTile(
                          leading: const Icon(Icons.restore_rounded),
                          title: const Text('恢复初始方案文件'),
                          subtitle: const Text('从安装包补齐文件，默认保留本机修改。'),
                          onTap: _busy ? null : () => _backup(restore: true, starter: true),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  _SectionHeader('方案列表'),
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: status.schemes.isEmpty
                        ? const ListTile(title: Text('暂无方案'))
                        : Column(
                            children: [
                              for (var i = 0; i < status.schemes.length; i++) ...[
                                if (i > 0) const Divider(height: 1, indent: 56),
                                ListTile(
                                  leading: Icon(
                                    status.schemes[i].active
                                        ? Icons.radio_button_checked_rounded
                                        : Icons.radio_button_off_rounded,
                                    color: status.schemes[i].active ? cs.primary : null,
                                  ),
                                  title: Text(status.schemes[i].name),
                                  subtitle: Text(
                                    status.schemes[i].relativePath.isNotEmpty
                                        ? status.schemes[i].relativePath
                                        : _formatBytes(status.schemes[i].sizeBytes),
                                  ),
                                  trailing: status.schemes[i].active
                                      ? const Chip(
                                          label: Text('当前', style: TextStyle(fontSize: 11.5)),
                                          visualDensity: VisualDensity.compact,
                                        )
                                      : const Text('切换'),
                                  onTap: _busy ? null : () => _activateScheme(status.schemes[i]),
                                ),
                              ],
                            ],
                          ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: _SectionHeader(
                          _currentRelDir.isEmpty ? '/rime' : '/rime/$_currentRelDir',
                        ),
                      ),
                      if (_currentRelDir.isNotEmpty)
                        TextButton.icon(
                          onPressed: () {
                            final idx = _currentRelDir.lastIndexOf('/');
                            _loadDir(idx < 0 ? '' : _currentRelDir.substring(0, idx));
                          },
                          icon: const Icon(Icons.arrow_upward_rounded, size: 16),
                          label: const Text('上级'),
                        ),
                      TextButton.icon(
                        onPressed: _busy ? null : _createNewFile,
                        icon: const Icon(Icons.note_add_outlined, size: 16),
                        label: const Text('新建'),
                      ),
                    ],
                  ),
                  Card(
                    clipBehavior: Clip.antiAlias,
                    child: _loadingFiles
                        ? const Padding(
                            padding: EdgeInsets.all(24),
                            child: Center(child: CircularProgressIndicator()),
                          )
                        : _files.isEmpty
                            ? const ListTile(
                                leading: Icon(Icons.folder_off_outlined),
                                title: Text('空目录'),
                              )
                            : Column(
                                children: [
                                  for (var i = 0; i < _files.length; i++) ...[
                                    if (i > 0) const Divider(height: 1, indent: 56),
                                    ListTile(
                                      leading: Icon(
                                        _files[i].isDir
                                            ? Icons.folder_rounded
                                            : Icons.description_outlined,
                                        color: _files[i].isDir ? cs.primary : null,
                                      ),
                                      title: Text(_files[i].name),
                                      subtitle: _files[i].isDir
                                          ? null
                                          : Text(_formatBytes(_files[i].sizeBytes)),
                                      trailing: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (!_files[i].isDir && _isEditableText(_files[i].name))
                                            IconButton(
                                              tooltip: '外部打开',
                                              onPressed: () => widget.schemeStore
                                                  .openFileExternal(_files[i].relativePath),
                                              icon: const Icon(Icons.open_in_new_rounded, size: 18),
                                            ),
                                          IconButton(
                                            tooltip: '删除',
                                            onPressed: () => _confirmDelete(_files[i]),
                                            icon: const Icon(Icons.delete_outline_rounded, size: 19),
                                          ),
                                        ],
                                      ),
                                      onTap: () {
                                        final f = _files[i];
                                        if (f.isDir) {
                                          _loadDir(f.relativePath);
                                        } else if (_isEditableText(f.name)) {
                                          _openTextEditor(f.relativePath, f.name);
                                        }
                                      },
                                    ),
                                  ],
                                ],
                              ),
                  ),
                ],
              ),
              if (_busy && _busyMessage != null)
                Positioned.fill(
                  child: ColoredBox(
                    color: Colors.black.withValues(alpha: 0.35),
                    child: Center(
                      child: Card(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const CircularProgressIndicator(),
                              const SizedBox(height: 12),
                              Text(_busyMessage ?? '处理中…'),
                            ],
                          ),
                        ),
                      ),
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

class _SchemeFileEditorPage extends StatefulWidget {
  final BoximeSchemeStore schemeStore;
  final String relativePath;
  final String displayName;
  final String initialContent;

  const _SchemeFileEditorPage({
    required this.schemeStore,
    required this.relativePath,
    required this.displayName,
    required this.initialContent,
  });

  @override
  State<_SchemeFileEditorPage> createState() => _SchemeFileEditorPageState();
}

class _SchemeFileEditorPageState extends State<_SchemeFileEditorPage> {
  late final TextEditingController _controller;
  bool _dirty = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialContent)
      ..addListener(() {
        if (!_dirty) setState(() => _dirty = true);
      });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      if (!await widget.schemeStore.writeFile(widget.relativePath, _controller.text)) {
        throw StateError('无法写入此文件');
      }
      if (!mounted) return;
      setState(() {
        _dirty = false;
        _saving = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('已保存')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.displayName),
        actions: [
          IconButton(
            tooltip: '外部打开',
            onPressed: () => widget.schemeStore.openFileExternal(widget.relativePath),
            icon: const Icon(Icons.open_in_new_rounded),
          ),
          TextButton.icon(
            onPressed: _saving ? null : _save,
            icon: const Icon(Icons.save_outlined, size: 18),
            label: Text(_dirty ? '保存*' : '保存'),
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(12),
        child: TextField(
          controller: _controller,
          maxLines: null,
          expands: true,
          textAlignVertical: TextAlignVertical.top,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String text;
  const _SectionHeader(this.text);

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
