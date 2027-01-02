import 'package:flutter/material.dart';

import '../models/layout.dart';
import '../settings/clipboard_store.dart';

Future<void> showClipboardEditor(
  BuildContext context,
  BoximeClipboardStore store,
  ClipboardEntry entry, {
  ThemePalette? palette,
}) async {
  final form = GlobalKey<FormState>();
  var text = entry.text;
  final scheme = Theme.of(context).colorScheme;
  final background = palette?.keyboardBg ?? scheme.surface;
  final ink = palette?.keyText ?? scheme.onSurface;
  final accent = palette?.accent ?? scheme.primary;
  final radius = palette?.cornerRadiusDp ?? 12;
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius));
  final outline = OutlineInputBorder(
    borderRadius: BorderRadius.circular(radius),
    borderSide: BorderSide(color: palette?.keyShadow ?? scheme.outline),
  );

  Future<void> save(BuildContext ctx) async {
    if (!form.currentState!.validate()) return;
    final ok = await store.editItem(entry, text);
    if (!ctx.mounted) return;
    Navigator.pop(ctx);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('记录已变更，请重新打开')),
      );
    }
  }

  Widget action(String label, Color fill, Color foreground, VoidCallback onTap) =>
      Expanded(
        child: FilledButton(
          onPressed: onTap,
          style: FilledButton.styleFrom(
            backgroundColor: fill,
            foregroundColor: foreground,
            overlayColor: palette?.keyPressed,
            minimumSize: const Size(0, 48),
            padding: const EdgeInsets.all(8),
            shape: shape,
            textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
              fontSize: 15, fontWeight: FontWeight.w600,
            ),
          ),
          child: Text(label),
        ),
      );

  await showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.38),
    builder: (ctx) => Dialog(
      insetPadding: const EdgeInsets.all(16),
      constraints: const BoxConstraints(maxWidth: 440),
      backgroundColor: background,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius + 8)),
      clipBehavior: Clip.antiAlias,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '编辑剪贴板',
              style: TextStyle(color: ink, fontSize: 18, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 14),
            Form(
              key: form,
              child: TextSelectionTheme(
                data: TextSelectionThemeData(
                  cursorColor: accent,
                  selectionColor: accent.withValues(alpha: 0.33),
                  selectionHandleColor: accent,
                ),
                child: TextFormField(
                  key: const Key('clipboard_editor'),
                  initialValue: entry.text,
                  autofocus: true,
                  minLines: 3,
                  maxLines: 6,
                  enableIMEPersonalizedLearning: false,
                  style: TextStyle(color: ink, fontSize: 16),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: palette?.keyBg ?? scheme.surfaceContainer,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    enabledBorder: outline,
                    focusedBorder: outline.copyWith(
                      borderSide: BorderSide(color: accent, width: 2),
                    ),
                    border: outline,
                    errorMaxLines: 2,
                    errorStyle: TextStyle(color: ink, fontSize: 14),
                  ),
                  onChanged: (value) => text = value,
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) return '内容不能为空';
                    if (value.length > BoximeClipboardStore.maxChars) return '内容过长，请缩短后保存';
                    return null;
                  },
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(children: [
              action('取消', palette?.functionKeyBg ?? scheme.surfaceContainerHighest,
                  ink, () => Navigator.pop(ctx)),
              const SizedBox(width: 10),
              action('保存', accent, palette?.accentText ?? scheme.onPrimary, () => save(ctx)),
            ]),
          ],
        ),
      ),
    ),
  );
}
