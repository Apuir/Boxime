import 'dart:async';

import 'package:flutter/material.dart';

import 'keyboard_controller.dart';

/// In-keyboard precision text-editing pad: 4-way cursor navigation, selection-mode
/// toggle, select-all / copy / cut / paste, line-home / line-end, and repeat backspace.
class TextEditPanelView extends StatefulWidget {
  final KeyboardController controller;

  const TextEditPanelView(this.controller, {super.key});

  @override
  State<TextEditPanelView> createState() => _TextEditPanelViewState();
}

class _TextEditPanelViewState extends State<TextEditPanelView> {
  Timer? _repeatDelay;
  Timer? _repeatTick;

  KeyboardController get c => widget.controller;

  void _startRepeat(VoidCallback action) {
    action();
    _stopRepeat();
    _repeatDelay = Timer(const Duration(milliseconds: 320), () {
      _repeatTick = Timer.periodic(const Duration(milliseconds: 70), (_) => action());
    });
  }

  void _stopRepeat() {
    _repeatDelay?.cancel();
    _repeatTick?.cancel();
    _repeatDelay = null;
    _repeatTick = null;
  }

  @override
  void dispose() {
    _stopRepeat();
    super.dispose();
  }

  Widget _actionButton({
    Key? key,
    required String label,
    IconData? icon,
    bool accent = false,
    bool repeat = false,
    required VoidCallback onFire,
  }) {
    final p = c.palette;
    final bg = accent ? p.accent : p.keyBg;
    final fg = accent ? p.accentText : p.keyText;
    final content = Container(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(p.cornerRadiusDp),
        boxShadow: p.elevationDp == 0
            ? null
            : [BoxShadow(color: p.keyShadow, offset: Offset(0, p.elevationDp))],
      ),
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) Icon(icon, size: 20, color: fg),
            if (icon != null && label.isNotEmpty) const SizedBox(height: 2),
            if (label.isNotEmpty)
              Text(
                label,
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: fg),
              ),
          ],
        ),
      ),
    );
    if (repeat) {
      return Semantics(
        button: true,
        label: label.isEmpty ? '方向键' : label,
        child: Listener(
          key: key,
          behavior: HitTestBehavior.opaque,
          onPointerDown: (_) => _startRepeat(onFire),
          onPointerUp: (_) => _stopRepeat(),
          onPointerCancel: (_) => _stopRepeat(),
          child: content,
        ),
      );
    }
    return Material(
      key: key,
      color: Colors.transparent,
      child: InkWell(
        onTap: onFire,
        borderRadius: BorderRadius.circular(p.cornerRadiusDp),
        child: content,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (c.browsingCommit) return _Replacements(c);
    final selecting = c.textEditSelecting;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
      child: Row(
        children: [
          // Left column: Select All / Copy / Cut / Paste
          Expanded(
            flex: 3,
            child: Column(
              children: [
                Expanded(
                  child: _actionButton(
                    key: const Key('text_edit_select_all'),
                    label: '全选',
                    icon: Icons.select_all_rounded,
                    onFire: () => c.runTextEditCommand('selectAll'),
                  ),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: _actionButton(
                    key: const Key('text_edit_copy'),
                    label: '复制',
                    icon: Icons.copy_rounded,
                    onFire: () => c.runTextEditCommand('copy'),
                  ),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: _actionButton(
                    key: const Key('text_edit_cut'),
                    label: '剪切',
                    icon: Icons.content_cut_rounded,
                    onFire: () => c.runTextEditCommand('cut'),
                  ),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: _actionButton(
                    key: const Key('text_edit_paste'),
                    label: '粘贴',
                    icon: Icons.content_paste_rounded,
                    onFire: () => c.runTextEditCommand('paste'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          // Center D-pad + Selection toggle
          Expanded(
            flex: 6,
            child: Column(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      Expanded(
                        child: _actionButton(
                          key: const Key('text_edit_home'),
                          label: '行首',
                          icon: Icons.first_page_rounded,
                          onFire: () => c.runTextEditCommand('moveHome'),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _actionButton(
                          key: const Key('text_edit_up'),
                          label: '',
                          icon: Icons.keyboard_arrow_up_rounded,
                          repeat: true,
                          onFire: () => c.runTextEditCommand('up'),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _actionButton(
                          key: const Key('text_edit_end'),
                          label: '行尾',
                          icon: Icons.last_page_rounded,
                          onFire: () => c.runTextEditCommand('moveEnd'),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(
                        child: _actionButton(
                          key: const Key('text_edit_left'),
                          label: '',
                          icon: Icons.keyboard_arrow_left_rounded,
                          repeat: true,
                          onFire: () => c.runTextEditCommand('left'),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _actionButton(
                          key: const Key('text_edit_select_toggle'),
                          label: selecting ? '选择中' : '选择',
                          icon: Icons.highlight_alt_rounded,
                          accent: selecting,
                          onFire: c.toggleTextEditSelection,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _actionButton(
                          key: const Key('text_edit_right'),
                          label: '',
                          icon: Icons.keyboard_arrow_right_rounded,
                          repeat: true,
                          onFire: () => c.runTextEditCommand('right'),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: Row(
                    children: [
                      Expanded(
                        child: _actionButton(
                          key: const Key('text_edit_backspace'),
                          label: '退格',
                          icon: Icons.backspace_outlined,
                          repeat: true,
                          onFire: () {
                            c.editor.performHaptic();
                            c.editor.deleteSurroundingText();
                          },
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _actionButton(
                          key: const Key('text_edit_down'),
                          label: '',
                          icon: Icons.keyboard_arrow_down_rounded,
                          repeat: true,
                          onFire: () => c.runTextEditCommand('down'),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: _actionButton(
                          key: const Key('text_edit_done'),
                          label: '完成',
                          icon: Icons.check_rounded,
                          accent: true,
                          onFire: () => c.setOverlay(KeyboardOverlay.none),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}


class _Replacements extends StatelessWidget {
  final KeyboardController c;
  const _Replacements(this.c);

  @override
  Widget build(BuildContext context) {
    final p = c.palette;
    final parts = c.originalSyllables;
    final chars = c.originalText.runes.toList();
    final choices = c.replacements;
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      children: [
        Text('原编码  ${c.originalCode}', style: TextStyle(color:p.hintText, fontSize:12)),
        if (parts.length == chars.length)
          Wrap(spacing: 4, children: [
            for (var i=0; i<parts.length; i++)
              TextButton(
                key: ValueKey('reselect_part_$i'),
                style: TextButton.styleFrom(
                  backgroundColor: c.replacementIndex == i ? p.accent : p.keyBg,
                  foregroundColor: c.replacementIndex == i ? p.accentText : p.keyText,
                ),
                onPressed: () => c.browseCommit(i),
                child: Text('${String.fromCharCode(chars[i])} ${parts[i]}'),
              ),
          ])
        else
          Text(c.originalText, style: TextStyle(color:p.keyText)),
        if (choices.isEmpty)
          Text('点按音节查看同音词', style: TextStyle(color:p.keyText)),
        for (final text in choices)
          TextButton(
            style:TextButton.styleFrom(alignment:Alignment.centerLeft, foregroundColor:p.keyText),
            onPressed: () => c.replaceCommit(text),
            child:Text(text, style:const TextStyle(fontSize:17)),
          ),
      ],
    );
  }
}
