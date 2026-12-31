import 'package:flutter/material.dart';

import '../settings/clipboard_store.dart';

Future<void> showClipboardEditor(
  BuildContext context,
  BoximeClipboardStore store,
  ClipboardEntry entry,
) async {
  final form = GlobalKey<FormState>();
  var text = entry.text;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('编辑剪贴板'),
      scrollable: true,
      content: Form(
        key: form,
        child: TextFormField(
          key: const Key('clipboard_editor'),
          initialValue: entry.text,
          autofocus: true,
          minLines: 2,
          maxLines: 6,
          enableIMEPersonalizedLearning: false,
          decoration: const InputDecoration(border: OutlineInputBorder()),
          onChanged: (value) => text = value,
          validator: (value) {
            if (value == null || value.trim().isEmpty) return '内容不能为空';
            if (value.length > BoximeClipboardStore.maxChars) return '内容过长，请缩短后保存';
            return null;
          },
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
        FilledButton(
          onPressed: () async {
            if (!form.currentState!.validate()) return;
            final ok = await store.editItem(entry, text);
            if (!ctx.mounted) return;
            Navigator.pop(ctx);
            if (!ok && context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('记录已变更，请重新打开')),
              );
            }
          },
          child: const Text('保存'),
        ),
      ],
    ),
  );
}
