import 'package:flutter/material.dart';

import '../../ffi/boxime_ffi.dart';

const _presets = {
  '': ('全拼', 'beijing'),
  'flypy': ('小鹤双拼', 'bwjk'),
  'zrm': ('自然码双拼', 'bzjy'),
  'mspy': ('微软双拼', 'bzj;'),
  'sogou': ('搜狗双拼', 'bzj;'),
};

class ShuangpinTile extends StatelessWidget {
  const ShuangpinTile({
    super.key,
    required this.value,
    required this.bridge,
    required this.onChanged,
  });

  final String value;
  final BoximeBridge bridge;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final preset = _presets[value.split(':').first];
    final customized = value.contains(':');
    final native = bridge;
    final invalid =
        preset == null ||
        (customized &&
            native is NativeBoximeBridge &&
            !native.validateShuangpin(value));
    return ListTile(
      title: const Text('26 键拼音方案'),
      subtitle: Text(
        invalid ? '方案无效，已使用全拼' : '${preset.$1}${customized ? ' · 自定义' : ''}',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () async {
        final next = await showDialog<String>(
          context: context,
          builder: (_) => _SchemeDialog(initial: value, bridge: bridge),
        );
        if (next != null && next != value && context.mounted) onChanged(next);
      },
    );
  }
}

class _SchemeDialog extends StatefulWidget {
  const _SchemeDialog({required this.initial, required this.bridge});

  final String initial;
  final BoximeBridge bridge;

  @override
  State<_SchemeDialog> createState() => _SchemeDialogState();
}

class _SchemeDialogState extends State<_SchemeDialog> {
  late String _preset;
  late final TextEditingController _mapping;
  String? _error;

  @override
  void initState() {
    super.initState();
    final name = widget.initial.split(':').first;
    _preset = _presets.containsKey(name) ? name : '';
    final separator = widget.initial.indexOf(':');
    _mapping = TextEditingController(
      text: separator < 0
          ? ''
          : widget.initial.substring(separator + 1).replaceAll(',', '\n'),
    );
  }

  @override
  void dispose() {
    _mapping.dispose();
    super.dispose();
  }

  void _save() {
    final rules = _mapping.text
        .toLowerCase()
        .split(RegExp(r'[,，\n]'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    if (_preset.isEmpty || rules.isEmpty) {
      Navigator.pop(context, _preset);
      return;
    }
    final native = widget.bridge;
    if (native is! NativeBoximeBridge) {
      setState(() => _error = '引擎不可用，无法校验自定义映射');
      return;
    }
    final scheme = '$_preset:${rules.join(',')}';
    if (!native.validateShuangpin(scheme)) {
      setState(() => _error = '请检查双键码和拼音，每个双键码只能定义一次');
      return;
    }
    Navigator.pop(context, scheme);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.all(16),
      title: const Text('26 键拼音方案'),
      content: SizedBox(
        width: 320,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              key: const Key('pinyin_scheme'),
              initialValue: _preset,
              isExpanded: true,
              decoration: const InputDecoration(border: OutlineInputBorder()),
              items: [
                for (final item in _presets.entries)
                  DropdownMenuItem(value: item.key, child: Text(item.value.$1)),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() {
                  _preset = value;
                  _error = null;
                });
              },
            ),
            const SizedBox(height: 12),
            Text('输入“北京”可按 ${_presets[_preset]!.$2}'),
            if (_preset.isNotEmpty) ...[
              const SizedBox(height: 20),
              TextField(
                key: const Key('shuangpin_overrides'),
                controller: _mapping,
                autocorrect: false,
                enableSuggestions: false,
                minLines: 2,
                maxLines: 5,
                maxLength: 8180,
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  labelText: '自定义映射（可选）',
                  alignLabelWithHint: true,
                  hintText: 'xx=han\nmp=yue',
                  helperText: '每行一组，如 xx=han。用 v 代表 ü。清空后恢复默认键位。',
                  helperMaxLines: 4,
                  errorText: _error,
                  errorMaxLines: 4,
                  counterText: '',
                ),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}
