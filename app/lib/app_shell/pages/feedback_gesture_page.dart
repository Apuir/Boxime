import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/settings.dart';
import '../../settings/settings_store.dart';

const _setupChannel = MethodChannel('com.boxime.ime/setup');

class FeedbackGestureSettingsPage extends StatelessWidget {
  final BoximeSettingsStore store;

  const FeedbackGestureSettingsPage({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final fb = store.settings.feedback;
        final g = store.settings.gesture;

        void updateFb(FeedbackSettings Function(FeedbackSettings) fn) {
          store.update((cur) => cur.copyWith(feedback: fn(cur.feedback)));
        }

        void updateGesture(GestureSettings Function(GestureSettings) fn) {
          store.update((cur) => cur.copyWith(gesture: fn(cur.gesture)));
        }

        return Scaffold(
          appBar: AppBar(title: const Text('交互反馈与手势')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              _Title('按键振动反馈'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: double.infinity,
                        child: SegmentedButton<VibrationMode>(
                          segments: const [
                            ButtonSegment(value: VibrationMode.system, label: Text('系统触感')),
                            ButtonSegment(value: VibrationMode.custom, label: Text('自定义强度')),
                            ButtonSegment(value: VibrationMode.off, label: Text('关闭')),
                          ],
                          selected: {fb.vibrationMode},
                          onSelectionChanged: (v) =>
                              updateFb((c) => c.copyWith(vibrationMode: v.first)),
                        ),
                      ),
                      if (fb.vibrationMode == VibrationMode.custom) ...[
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            const Text('自定义振动强度（0–10 档）', style: TextStyle(fontWeight: FontWeight.w600)),
                            const Spacer(),
                            Text('${fb.vibrationLevel} 档'),
                          ],
                        ),
                        Slider(
                          value: fb.vibrationLevel.toDouble(),
                          min: 0,
                          max: 10,
                          divisions: 10,
                          onChanged: (v) => updateFb((c) => c.copyWith(vibrationLevel: v.round())),
                        ),
                      ],
                      if (fb.vibrationMode != VibrationMode.off)
                        SwitchListTile.adaptive(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('忽略系统触感设置'),
                          value: fb.vibrationIgnoreSystem,
                          onChanged: (v) => updateFb((c) => c.copyWith(vibrationIgnoreSystem: v)),
                        ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: OutlinedButton.icon(
                          onPressed: () {
                            _setupChannel.invokeMethod<void>('testFeedback').catchError((_) {});
                          },
                          icon: const Icon(Icons.vibration_rounded, size: 17),
                          label: const Text('测试反馈'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _Title('按键音效与弹出预览'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                  child: Column(
                    children: [
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('按键音效'),
                        value: fb.soundEnabled,
                        onChanged: (v) => updateFb((c) => c.copyWith(soundEnabled: v)),
                      ),
                      if (fb.soundEnabled) ...[
                        Row(
                          children: [
                            const Text('音效音量'),
                            const Spacer(),
                            Text('${(fb.soundVolume * 100).round()}%'),
                          ],
                        ),
                        Slider(
                          value: fb.soundVolume,
                          min: 0.05,
                          max: 1.0,
                          onChanged: (v) => updateFb((c) => c.copyWith(soundVolume: v)),
                        ),
                      ],
                      const Divider(height: 1),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('长按气泡预览'),
                        value: fb.showKeyPopup,
                        onChanged: (v) => updateFb((c) => c.copyWith(showKeyPopup: v)),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _Title('上滑手势与光标灵敏度'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('长按空格打开语音'),
                        subtitle: const Text('九键、全键和英文键盘均可用'),
                        value: g.longPressSpaceVoice,
                        onChanged: (v) => updateGesture((c) => c.copyWith(longPressSpaceVoice: v)),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('双击空格输入句号'),
                        subtitle: const Text('文字后连按两次空格，中文输入句号，英文输入句点和空格。无痕时停用。'),
                        value: g.doubleSpacePeriod,
                        onChanged: (v) => updateGesture((c) => c.copyWith(doubleSpacePeriod: v)),
                      ),
                      const SizedBox(height: 8),
                      const Text('符号手势', style: TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<SymbolGestureMode>(
                        initialValue: g.symbolGestureMode,
                        decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true),
                        items: [
                          for (final m in SymbolGestureMode.values)
                            DropdownMenuItem(value: m, child: Text(m.label)),
                        ],
                        onChanged: (v) {
                          if (v != null) updateGesture((c) => c.copyWith(symbolGestureMode: v));
                        },
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          const Text('长按延迟'),
                          const Spacer(),
                          Text('${g.longPressDelayMs} ms'),
                        ],
                      ),
                      Slider(
                        value: g.longPressDelayMs.toDouble(),
                        min: 140,
                        max: 520,
                        divisions: 19,
                        onChanged: (v) => updateGesture((c) => c.copyWith(longPressDelayMs: v.round())),
                      ),
                      Row(
                        children: [
                          const Text('上滑距离'),
                          const Spacer(),
                          Text('${g.swipeUpRatio.toStringAsFixed(2)}×'),
                        ],
                      ),
                      Slider(
                        value: g.swipeUpRatio,
                        min: 0.4,
                        max: 1.5,
                        onChanged: (v) => updateGesture((c) => c.copyWith(swipeUpRatio: v)),
                      ),
                      Row(
                        children: [
                          const Text('上滑角度'),
                          const Spacer(),
                          Text(g.swipeUpDirectionTan.toStringAsFixed(1)),
                        ],
                      ),
                      Slider(
                        value: g.swipeUpDirectionTan,
                        min: 0.5,
                        max: 4.0,
                        onChanged: (v) => updateGesture((c) => c.copyWith(swipeUpDirectionTan: v)),
                      ),
                      Row(
                        children: [
                          const Text('光标滑行步距'),
                          const Spacer(),
                          Text('${g.cursorStepDp.round()} dp'),
                        ],
                      ),
                      Slider(
                        value: g.cursorStepDp,
                        min: 6,
                        max: 24,
                        divisions: 18,
                        onChanged: (v) => updateGesture((c) => c.copyWith(cursorStepDp: v)),
                      ),
                    ],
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
