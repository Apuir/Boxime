import 'package:flutter/material.dart';

import '../models/layout.dart';
import '../models/settings.dart';
import 'keyboard_controller.dart';

class ToolVisualSpec {
  final IconData icon;
  final String label;
  final String tooltip;
  final bool active;

  const ToolVisualSpec({
    required this.icon,
    required this.label,
    required this.tooltip,
    this.active = false,
  });
}

ToolVisualSpec describeTool(BoximeToolId tool, KeyboardController c) {
  return switch (tool) {
    BoximeToolId.layoutSwitch => c.chineseSlot == KeyboardKind.t9
        ? const ToolVisualSpec(
            icon: Icons.keyboard_outlined,
            label: '26键',
            tooltip: '切换到26键全拼',
          )
        : const ToolVisualSpec(
            icon: Icons.dialpad_rounded,
            label: '九键',
            tooltip: '切换到九键拼音',
          ),
    BoximeToolId.clipboard => ToolVisualSpec(
        icon: Icons.content_paste_rounded,
        label: '剪贴板',
        tooltip: '剪贴板历史',
        active: c.overlay == KeyboardOverlay.clipboardPanel,
      ),
    BoximeToolId.phrases => ToolVisualSpec(
        icon: Icons.bolt_rounded,
        label: '常用语',
        tooltip: '常用语快捷上屏',
        active: c.overlay == KeyboardOverlay.phrasePanel,
      ),
    BoximeToolId.textEdit => ToolVisualSpec(
        icon: Icons.text_fields_rounded,
        label: '编辑',
        tooltip: '文本编辑与光标选择',
        active: c.overlay == KeyboardOverlay.textEditPanel,
      ),
    BoximeToolId.resize => ToolVisualSpec(
        icon: Icons.aspect_ratio_rounded,
        label: '调大小',
        tooltip: '调整键盘大小与单手靠边',
        active: c.overlay == KeyboardOverlay.resizeMode,
      ),
    BoximeToolId.floating => ToolVisualSpec(
        icon: c.isFloating ? Icons.dock_rounded : Icons.picture_in_picture_alt_rounded,
        label: c.isFloating ? '停靠' : '悬浮',
        tooltip: c.isFloating ? '恢复停靠键盘' : '切换悬浮键盘',
        active: c.isFloating,
      ),
    BoximeToolId.oneHanded => ToolVisualSpec(
        icon: c.activeGeometry.horizontalAlign == KeyboardHorizontalAlign.left
            ? Icons.align_horizontal_left_rounded
            : Icons.align_horizontal_right_rounded,
        label: '单手',
        tooltip: c.isOneHanded ? '恢复全宽键盘' : '开启单手模式',
        active: c.isOneHanded,
      ),
    BoximeToolId.symbol => ToolVisualSpec(
        icon: Icons.emoji_symbols_rounded,
        label: '符号',
        tooltip: '符号面板',
        active: c.kind == KeyboardKind.symbol,
      ),
    BoximeToolId.number => ToolVisualSpec(
        icon: Icons.pin_outlined,
        label: '数字',
        tooltip: '数字键盘',
        active: c.kind == KeyboardKind.number,
      ),
    BoximeToolId.theme => const ToolVisualSpec(
        icon: Icons.palette_outlined,
        label: '主题',
        tooltip: '切换键盘主题风格',
      ),
    BoximeToolId.voice => const ToolVisualSpec(
        icon: Icons.mic_none_rounded,
        label: '语音',
        tooltip: '离线语音输入',
      ),
    BoximeToolId.handwriting => const ToolVisualSpec(
        icon: Icons.draw_outlined,
        label: '手写',
        tooltip: '手写输入',
      ),
    BoximeToolId.settings => const ToolVisualSpec(
        icon: Icons.tune_rounded,
        label: '设置',
        tooltip: '打开输入法设置',
      ),
    BoximeToolId.dismiss => const ToolVisualSpec(
        icon: Icons.keyboard_hide_outlined,
        label: '收起',
        tooltip: '收起键盘',
      ),
  };
}
