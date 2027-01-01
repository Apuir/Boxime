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
  final b = c.settings.inputBehavior;
  return switch (tool) {
    BoximeToolId.convert => const ToolVisualSpec(
        icon: Icons.calculate_outlined,
        label: '本地转换',
        tooltip: '算式、单位、金额与日期',
      ),
    BoximeToolId.incognito => ToolVisualSpec(
        icon: c.settings.incognito ? Icons.shield_rounded : Icons.shield_outlined,
        label: '无痕输入',
        tooltip: c.settings.incognito ? '关闭无痕输入' : '开启无痕输入',
        active: c.settings.incognito,
      ),
    BoximeToolId.undo => const ToolVisualSpec(
        icon: Icons.undo_rounded,
        label: '撤销',
        tooltip: '撤销',
      ),
    BoximeToolId.redo => const ToolVisualSpec(
        icon: Icons.redo_rounded,
        label: '重做',
        tooltip: '重做',
      ),
    BoximeToolId.layoutSwitch when c.english => ToolVisualSpec(
        icon: switch (c.chineseSlot) {
          KeyboardKind.t9 => Icons.dialpad_rounded,
          KeyboardKind.handwriting => Icons.draw_outlined,
          _ => Icons.keyboard_outlined,
        },
        label: '中文',
        tooltip: '返回中文键盘',
      ),
    BoximeToolId.layoutSwitch => switch (c.chineseSlot) {
        KeyboardKind.t9 => const ToolVisualSpec(
            icon: Icons.keyboard_outlined,
            label: '26键',
            tooltip: '切换到26键',
          ),
        KeyboardKind.qwerty => const ToolVisualSpec(
            icon: Icons.draw_outlined,
            label: '手写',
            tooltip: '切换到手写',
          ),
        _ => const ToolVisualSpec(
            icon: Icons.dialpad_rounded,
            label: '九键',
            tooltip: '切换到九键',
          ),
      },
    BoximeToolId.clipboard => ToolVisualSpec(
        icon: Icons.content_paste_rounded,
        label: '剪贴板',
        tooltip: '剪贴板',
        active: c.overlay == KeyboardOverlay.clipboardPanel,
      ),
    BoximeToolId.phrases => ToolVisualSpec(
        icon: Icons.bolt_rounded,
        label: '常用语',
        tooltip: '常用语',
        active: c.overlay == KeyboardOverlay.phrasePanel,
      ),
    BoximeToolId.textEdit => ToolVisualSpec(
        icon: Icons.open_with_rounded,
        label: '编辑',
        tooltip: '文本编辑',
        active: c.overlay == KeyboardOverlay.textEditPanel,
      ),
    BoximeToolId.emoji => ToolVisualSpec(
        icon: Icons.sentiment_satisfied_alt_rounded,
        label: '表情',
        tooltip: '表情面板',
        active: c.kind == KeyboardKind.emoji,
      ),
    BoximeToolId.emojiCandidates => ToolVisualSpec(
        icon: Icons.mood_rounded,
        label: '表情输入',
        tooltip: '表情输入',
        active: b.enableEmojiCandidates,
      ),
    BoximeToolId.prediction => ToolVisualSpec(
        icon: Icons.auto_awesome_outlined,
        label: '候选预测',
        tooltip: '候选预测',
        active: b.enablePrediction,
      ),
    BoximeToolId.candidateComment => ToolVisualSpec(
        icon: Icons.subtitles_outlined,
        label: '候选注释',
        tooltip: '候选注释',
        active: b.showCandidateComment,
      ),
    BoximeToolId.halfWidthPunct => ToolVisualSpec(
        icon: Icons.code_rounded,
        label: '半角标点',
        tooltip: '半角标点',
        active: b.halfWidthPunctuation,
      ),
    BoximeToolId.abbreviation => ToolVisualSpec(
        icon: Icons.short_text_rounded,
        label: '首字母简拼',
        tooltip: '首字母简拼',
        active: b.enableAbbreviation,
      ),
    BoximeToolId.resize => ToolVisualSpec(
        icon: Icons.aspect_ratio_rounded,
        label: '调大小',
        tooltip: '调整大小',
        active: c.overlay == KeyboardOverlay.resizeMode,
      ),
    BoximeToolId.floating => ToolVisualSpec(
        icon: c.isFloating ? Icons.dock_rounded : Icons.picture_in_picture_alt_rounded,
        label: c.isFloating ? '停靠' : '悬浮',
        tooltip: c.isFloating ? '恢复停靠' : '悬浮键盘',
        active: c.isFloating,
      ),
    BoximeToolId.oneHanded => ToolVisualSpec(
        icon: c.activeGeometry.horizontalAlign == KeyboardHorizontalAlign.left
            ? Icons.align_horizontal_left_rounded
            : Icons.align_horizontal_right_rounded,
        label: '单手',
        tooltip: '单手模式',
        active: c.isOneHanded,
      ),
    BoximeToolId.symbol => ToolVisualSpec(
        icon: Icons.emoji_symbols_rounded,
        label: '符号',
        tooltip: '符号',
        active: c.kind == KeyboardKind.symbol,
      ),
    BoximeToolId.number => ToolVisualSpec(
        icon: Icons.pin_outlined,
        label: '数字',
        tooltip: '数字',
        active: c.kind == KeyboardKind.number,
      ),
    BoximeToolId.theme => ToolVisualSpec(
        icon: Icons.palette_outlined,
        label: '主题',
        tooltip: '选择主题',
        active: c.overlay == KeyboardOverlay.themePicker,
      ),
    BoximeToolId.voice => ToolVisualSpec(
        icon: Icons.mic_none_rounded,
        label: '语音',
        tooltip: '离线语音',
        active: c.overlay == KeyboardOverlay.voiceOverlay,
      ),
    BoximeToolId.handwriting => ToolVisualSpec(
        icon: Icons.draw_outlined,
        label: '手写找字',
        tooltip: '手写找字',
        active: c.handwritingTemporary,
      ),
    BoximeToolId.reloadEngine => const ToolVisualSpec(
        icon: Icons.refresh_rounded,
        label: '重启引擎',
        tooltip: '重新加载方案词库',
      ),
    BoximeToolId.settings => const ToolVisualSpec(
        icon: Icons.tune_rounded,
        label: '设置',
        tooltip: '设置',
      ),
    BoximeToolId.dismiss => const ToolVisualSpec(
        icon: Icons.keyboard_hide_outlined,
        label: '收起',
        tooltip: '收起键盘',
      ),
  };
}
