import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../models/engine.dart';

class PersonalWordsPage extends StatefulWidget {
  const PersonalWordsPage({super.key});

  @override
  State<PersonalWordsPage> createState() => _PersonalWordsState();
}

class _PersonalWordsState extends State<PersonalWordsPage> {
  static const _channel = MethodChannel('com.boxime.ime/setup');
  final _selected = <String>{};
  List<Json> _entries = [], _preferences = [], _rows = [];
  bool _busy = false;
  String _query = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    _run({'action': 'list'});
  }

  void _message(String text) {
    if (mounted)
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  List<Json> _objects(Object? values) =>
      (values as List).map((v) => Json.from(v as Map)).toList();

  Future<void> _run(Json command) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'personalWords',
        command,
      );
      if (!mounted || result == null) throw StateError('unavailable');
      _entries = _objects(result['entries']);
      _preferences = _objects(result['preferences']);
      final byWord = {
        for (final entry in _entries) entry['word'] as String: {...entry},
      };
      for (final record in _preferences) {
        if (record['prev'] != '') continue;
        final word = record['word'] as String;
        final row = byWord.putIfAbsent(word, () => {'word': word});
        row['count'] = record['good'];
        row['bad'] = record['bad'];
      }
      _selected.clear();
      _rows = byWord.values.toList();
    } catch (_) {
      _error = '操作失败，请检查输入引擎、词条格式和可用空间';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit([Json? old]) async {
    final entry = await showDialog<Json>(
      context: context,
      builder: (_) => _WordEditor(old),
    );
    if (entry != null && mounted) {
      await _run({'action': 'save', 'previous': old?['word'], 'entry': entry});
    }
  }

  Future<void> _forget(List<String> words) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('忘记 ${words.length} 个词？'),
        content: const Text('移除所选词条、固定和关联的个人词频。系统词典仍会提供匹配候选。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('忘记'),
          ),
        ],
      ),
    );
    if (accepted == true && mounted)
      await _run({'action': 'forget', 'words': words});
  }

  Future<void> _export() async {
    var manual = true, learned = false;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('导出个人词库'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('备份为明文文件，请妥善保管。'),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('手动和固定词条'),
                value: manual,
                onChanged: (v) => update(() => manual = v!),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('自动造词、词频和前文'),
                value: learned,
                onChanged: (v) => update(() => learned = v!),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: manual || learned
                  ? () => Navigator.pop(ctx, true)
                  : null,
              child: const Text('选择文件'),
            ),
          ],
        ),
      ),
    );
    if (accepted != true || !mounted) return;
    final data = jsonEncode({
      'format': 'boxime-words',
      'version': 1,
      'entries': _entries
          .where((e) => e['automatic'] == true ? learned : manual)
          .toList(),
      'preferences': learned ? _preferences : [],
    });
    try {
      if (await _channel.invokeMethod<bool>('writeBackup', data) == true)
        _message('个人词库已导出');
    } catch (_) {
      _message('导出失败，请检查文件权限与空间');
    }
  }

  Future<void> _import() async {
    try {
      final text = await _channel.invokeMethod<String>('readBackup');
      if (text == null || !mounted) return;
      final data = jsonDecode(text) as Json;
      if (data['format'] != 'boxime-words' || data['version'] != 1)
        throw const FormatException();
      final entries = _objects(data['entries']);
      final prefs = _objects(data['preferences']);
      final names = _rows.map((e) => e['word']).toSet();
      final existing = entries.where((e) => names.contains(e['word'])).length;
      final replace = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('导入个人词库'),
          content: Text(
            '${entries.length} 个词条，含 $existing 个同名词。另有 ${prefs.length} 条词频记录。选择冲突处理方式。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('覆盖同名'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('保留本机'),
            ),
          ],
        ),
      );
      if (replace != null && mounted)
        await _run({
          'action': 'import',
          'entries': entries,
          'preferences': prefs,
          'overwrite': replace,
        });
    } catch (_) {
      _message('无法读取个人词库，请检查文件格式和版本');
    }
  }

  void _toggle(String word) => setState(() {
    if (!_selected.add(word)) _selected.remove(word);
  });

  @override
  Widget build(BuildContext context) {
    final rows = _rows
        .where(
          (row) => ['word', 'code', 'short'].any(
            (k) => row[k]?.toString().toLowerCase().contains(_query) == true,
          ),
        )
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(_selected.isEmpty ? '个人词库' : '已选 ${_selected.length}'),
        actions: [
          if (_selected.isNotEmpty) ...[
            IconButton(
              tooltip: '取消选择',
              icon: const Icon(Icons.clear),
              onPressed: () => setState(_selected.clear),
            ),
            IconButton(
              tooltip: '忘记所选',
              icon: const Icon(Icons.delete_outline),
              onPressed: _busy ? null : () => _forget(_selected.toList()),
            ),
          ] else
            PopupMenuButton<String>(
              enabled: !_busy,
              onSelected: (action) {
                if (action == 'import') _import();
                if (action == 'export') _export();
                if (action == 'all')
                  setState(
                    () =>
                        _selected.addAll(rows.map((r) => r['word'] as String)),
                  );
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'import', child: Text('导入个人词库')),
                PopupMenuItem(value: 'export', child: Text('导出个人词库')),
                PopupMenuItem(value: 'all', child: Text('全选搜索结果')),
              ],
            ),
        ],
      ),
      floatingActionButton: _selected.isEmpty
          ? FloatingActionButton(
              tooltip: '添加词语',
              onPressed: _busy ? null : () => _edit(),
              child: const Icon(Icons.add),
            )
          : null,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: TextField(
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: '查找词语、拼音或简拼',
                border: OutlineInputBorder(),
              ),
              onChanged: (s) => setState(() => _query = s.trim().toLowerCase()),
            ),
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_error != null)
            ListTile(
              title: Text(_error!),
              trailing: TextButton(
                onPressed: () => _run({'action': 'list'}),
                child: const Text('刷新'),
              ),
            ),
          if (!_busy && _error == null && rows.isEmpty)
            Padding(
              padding: const EdgeInsets.all(28),
              child: Text(
                _query.isEmpty ? '暂无个人记录。选词后会在这里显示，也可点右下角添加。' : '未找到匹配词条',
              ),
            ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.only(bottom: 96),
              itemCount: rows.length,
              itemBuilder: (_, i) {
                final row = rows[i];
                final word = row['word'] as String;
                final source = row['pinned'] == true
                    ? '固定首选'
                    : row['code'] == null
                    ? '个人学习'
                    : row['automatic'] == true
                    ? '自动造词'
                    : '手动添加';
                return ListTile(
                  selected: _selected.contains(word),
                  enabled: !_busy,
                  title: Text(word),
                  leading: _selected.isNotEmpty
                      ? Checkbox(
                          value: _selected.contains(word),
                          onChanged: (_) => _toggle(word),
                        )
                      : null,
                  subtitle: Text(
                    [
                      source,
                      if (row['code'] != null) row['code'],
                      if (row['count'] != null)
                        '词频 ${(row['count'] as num).toStringAsFixed(1)}',
                    ].join(' · '),
                  ),
                  onTap: () => _selected.isEmpty ? _edit(row) : _toggle(word),
                  onLongPress: () => _toggle(word),
                  trailing: _selected.isEmpty
                      ? IconButton(
                          tooltip: '忘记该词',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => _forget([word]),
                        )
                      : null,
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _WordEditor extends StatefulWidget {
  final Json? initial;
  const _WordEditor(this.initial);
  @override
  State<_WordEditor> createState() => _WordEditorState();
}

class _WordEditorState extends State<_WordEditor> {
  late String word = widget.initial?['word'] as String? ?? '';
  late String code = widget.initial?['code'] as String? ?? '';
  late String short = widget.initial?['short'] as String? ?? '';
  late bool pinned = widget.initial?['pinned'] == true;
  late double weight = (widget.initial?['weight'] as num? ?? 0).toDouble();

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.initial == null ? '添加词语' : '编辑个人词条'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextFormField(
            initialValue: word,
            decoration: const InputDecoration(labelText: '词语'),
            onChanged: (v) => setState(() => word = v.trim()),
          ),
          TextFormField(
            initialValue: code,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: '拼音或英文编码',
              hintText: 'zhi xiang',
            ),
            onChanged: (v) => setState(() => code = v.trim()),
          ),
          TextFormField(
            initialValue: short,
            autocorrect: false,
            decoration: const InputDecoration(labelText: '自定义简拼（可选）'),
            onChanged: (v) => short = v.trim(),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('固定首选'),
            value: pinned,
            onChanged: (v) => setState(() => pinned = v),
          ),
          Text('排序权重 ${weight.toInt()}'),
          Slider(
            value: weight,
            min: -4,
            max: 4,
            divisions: 8,
            onChanged: (v) => setState(() => weight = v),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: word.isEmpty || code.isEmpty
            ? null
            : () => Navigator.pop(context, {
                'word': word,
                'code': code,
                'short': short,
                'pinned': pinned,
                'weight': weight.toInt(),
              }),
        child: const Text('保存'),
      ),
    ],
  );
}
