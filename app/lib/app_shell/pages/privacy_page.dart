import 'package:flutter/material.dart';

import '../../models/settings.dart';
import '../../settings/settings_store.dart';

class PrivacyPage extends StatelessWidget {
  final BoximeSettingsStore store;
  const PrivacyPage({super.key, required this.store});

  Future<void> _add(BuildContext context) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _PackageDialog(existing: store.settings.incognitoPackages),
    );
    if (name != null && context.mounted) {
      store.update((s) => s.copyWith(incognitoPackages: [...s.incognitoPackages, name]));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('隐私与无痕输入')),
    body: ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final s = store.settings;
        return ListView(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 28),
          children: [
            SwitchListTile.adaptive(
              key: const Key('incognito_switch'),
              title: const Text('无痕输入'),
              subtitle: const Text('暂停个人学习、上下文联想和剪贴板自动记录。也可以从键盘工具箱开关。'),
              value: s.incognito,
              onChanged: (v) => store.update((s) => s.copyWith(incognito: v)),
            ),
            const Divider(),
            ListTile(
              title: const Text('自动启用无痕输入'),
              subtitle: const Text('下列应用始终使用无痕输入。按包名匹配，无需读取已安装应用列表。'),
              trailing: IconButton(
                key: const Key('incognito_add'),
                tooltip: '添加应用包名',
                icon: const Icon(Icons.add_rounded),
                onPressed: () => _add(context),
              ),
            ),
            for (final package in s.incognitoPackages)
              ListTile(
                title: Text(package),
                trailing: IconButton(
                  tooltip: '移除 $package',
                  icon: const Icon(Icons.remove_circle_outline_rounded),
                  onPressed: () => store.update(
                    (s) => s.copyWith(incognitoPackages: [...s.incognitoPackages]..remove(package)),
                  ),
                ),
              ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                '密码框始终停用预编辑和候选。应用要求禁止个性化时，个人学习保持关闭。无痕输入仅影响本输入法，接收文字的应用仍可保存内容。',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                  height: 1.6,
                ),
              ),
            ),
          ],
        );
      },
    ),
  );
}

class _PackageDialog extends StatefulWidget {
  final List<String> existing;
  const _PackageDialog({required this.existing});

  @override
  State<_PackageDialog> createState() => _PackageDialogState();
}

class _PackageDialogState extends State<_PackageDialog> {
  final _formKey = GlobalKey<FormState>();
  String _name = '';

  void _submit() {
    if (_formKey.currentState!.validate()) Navigator.of(context).pop(_name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('添加应用包名'),
    content: Form(
      key: _formKey,
      child: TextFormField(
        autofocus: true,
        enableSuggestions: false,
        autocorrect: false,
        enableIMEPersonalizedLearning: false,
        decoration: const InputDecoration(labelText: '包名', hintText: 'com.example.chat'),
        onChanged: (v) => _name = v.trim(),
        onFieldSubmitted: (_) => _submit(),
        validator: (_) {
          if (!BoximeSettings.validPackageName(_name)) return '请输入完整的应用包名';
          if (widget.existing.contains(_name)) return '已添加这个应用';
          return null;
        },
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
      FilledButton(onPressed: _submit, child: const Text('添加')),
    ],
  );
}
