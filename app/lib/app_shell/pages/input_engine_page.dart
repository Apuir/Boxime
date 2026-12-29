import 'package:flutter/material.dart';

import '../../ffi/boxime_ffi.dart';
import '../../models/settings.dart';
import '../../settings/settings_store.dart';

class InputEngineSettingsPage extends StatelessWidget {
  final BoximeSettingsStore store;
  final BoximeBridge bridge;

  const InputEngineSettingsPage({
    super.key,
    required this.store,
    required this.bridge,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final b = store.settings.inputBehavior;

        void updateBehavior(InputBehaviorSettings Function(InputBehaviorSettings) fn) {
          store.update((cur) => cur.copyWith(inputBehavior: fn(cur.inputBehavior)));
        }

        final allFuzzyOn = b.fuzzyZhZ &&
            b.fuzzyChC &&
            b.fuzzyShS &&
            b.fuzzyAnAng &&
            b.fuzzyEnEng &&
            b.fuzzyInIng &&
            b.fuzzyNL;

        return Scaffold(
          appBar: AppBar(title: const Text('上屏、候选与引擎')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              _Title('上屏与回车行为'),
              Card(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('输入框实时上屏模式', style: TextStyle(fontWeight: FontWeight.w600)),
                          const SizedBox(height: 8),
                          DropdownButtonFormField<ComposingPreviewMode>(
                            initialValue: b.previewMode,
                            decoration: const InputDecoration(
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                            items: [
                              for (final m in ComposingPreviewMode.values)
                                DropdownMenuItem(value: m, child: Text(m.label)),
                            ],
                            onChanged: (v) {
                              if (v != null) updateBehavior((c) => c.copyWith(previewMode: v));
                            },
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    SwitchListTile.adaptive(
                      title: const Text('切换中英或键盘时保留未上屏内容'),
                      subtitle: const Text('关闭时切走会直接清空未完成的拼音串'),
                      value: b.commitOnSwitch,
                      onChanged: (v) => updateBehavior((c) => c.copyWith(commitOnSwitch: v)),
                    ),
                    const Divider(height: 1),
                    SwitchListTile.adaptive(
                      title: const Text('回车按输入框语义执行'),
                      subtitle: const Text('根据输入框自动切换为搜索、发送、下一步或换行'),
                      value: b.enterFollowsEditorAction,
                      onChanged: (v) =>
                          updateBehavior((c) => c.copyWith(enterFollowsEditorAction: v)),
                    ),
                    const Divider(height: 1),
                    SwitchListTile.adaptive(
                      title: const Text('中文模式下使用半角标点'),
                      subtitle: const Text('开启后中文键位上的句号/逗号输出 . / , 而非 。 / ，'),
                      value: b.halfWidthPunctuation,
                      onChanged: (v) =>
                          updateBehavior((c) => c.copyWith(halfWidthPunctuation: v)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _Title('候选词显示'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          const Text('候选词字号', style: TextStyle(fontWeight: FontWeight.w600)),
                          const Spacer(),
                          Text('${b.candidateFontSizeSp.round()} sp'),
                        ],
                      ),
                      Slider(
                        value: b.candidateFontSizeSp,
                        min: 15,
                        max: 24,
                        divisions: 9,
                        onChanged: (v) =>
                            updateBehavior((c) => c.copyWith(candidateFontSizeSp: v)),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('显示候选拼音注释'),
                        subtitle: const Text('在候选下方展示对应全拼注释'),
                        value: b.showCandidateComment,
                        onChanged: (v) =>
                            updateBehavior((c) => c.copyWith(showCandidateComment: v)),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('显示候选序号'),
                        value: b.showCandidateIndex,
                        onChanged: (v) => updateBehavior((c) => c.copyWith(showCandidateIndex: v)),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('显示候选分隔边框'),
                        value: b.showCandidateBorder,
                        onChanged: (v) =>
                            updateBehavior((c) => c.copyWith(showCandidateBorder: v)),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _Title('拼音方案、简拼与模糊音'),
              Card(
                child: Column(
                  children: [
                    SwitchListTile.adaptive(
                      title: const Text('首字母简拼总开关'),
                      subtitle: const Text('开启后 26 键与九键均支持首字母简拼'),
                      value: b.enableAbbreviation,
                      onChanged: (v) => updateBehavior((c) => c.copyWith(enableAbbreviation: v)),
                    ),
                    const Divider(height: 1),
                    SwitchListTile.adaptive(
                      title: const Text('26 键多音节邻键纠错'),
                      subtitle: const Text('仅对无精确拼音的多音节误触生效，单音节有效拼音绝不篡改'),
                      value: b.enableTypoCorrection,
                      onChanged: (v) =>
                          updateBehavior((c) => c.copyWith(enableTypoCorrection: v)),
                    ),
                    const Divider(height: 1),
                    SwitchListTile.adaptive(
                      title: const Text('6 组常用模糊音总开关'),
                      subtitle: const Text('平翘舌 / 前后鼻音 / n-l，默认全开'),
                      value: allFuzzyOn,
                      onChanged: (v) => updateBehavior(
                        (c) => c.copyWith(
                          fuzzyZhZ: v,
                          fuzzyChC: v,
                          fuzzyShS: v,
                          fuzzyAnAng: v,
                          fuzzyEnEng: v,
                          fuzzyInIng: v,
                          fuzzyNL: v,
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilterChip(
                            label: const Text('zh ↔ z'),
                            selected: b.fuzzyZhZ,
                            onSelected: (v) => updateBehavior((c) => c.copyWith(fuzzyZhZ: v)),
                          ),
                          FilterChip(
                            label: const Text('ch ↔ c'),
                            selected: b.fuzzyChC,
                            onSelected: (v) => updateBehavior((c) => c.copyWith(fuzzyChC: v)),
                          ),
                          FilterChip(
                            label: const Text('sh ↔ s'),
                            selected: b.fuzzyShS,
                            onSelected: (v) => updateBehavior((c) => c.copyWith(fuzzyShS: v)),
                          ),
                          FilterChip(
                            label: const Text('an ↔ ang'),
                            selected: b.fuzzyAnAng,
                            onSelected: (v) => updateBehavior((c) => c.copyWith(fuzzyAnAng: v)),
                          ),
                          FilterChip(
                            label: const Text('en ↔ eng'),
                            selected: b.fuzzyEnEng,
                            onSelected: (v) => updateBehavior((c) => c.copyWith(fuzzyEnEng: v)),
                          ),
                          FilterChip(
                            label: const Text('in ↔ ing'),
                            selected: b.fuzzyInIng,
                            onSelected: (v) => updateBehavior((c) => c.copyWith(fuzzyInIng: v)),
                          ),
                          FilterChip(
                            label: const Text('n ↔ l'),
                            selected: b.fuzzyNL,
                            onSelected: (v) => updateBehavior((c) => c.copyWith(fuzzyNL: v)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _Title('词库与学习数据'),
              Card(
                child: Column(
                  children: [
                    const ListTile(
                      leading: Icon(Icons.library_books_outlined),
                      title: Text('内置方案与词库'),
                      subtitle: Text('万象拼音 18.4.2 词库 mmap 解码 + Rust 联合词格 Viterbi'),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: Icon(Icons.cleaning_services_outlined, color: Theme.of(context).colorScheme.error),
                      title: Text(
                        '重置本地用户学习词库',
                        style: TextStyle(color: Theme.of(context).colorScheme.error),
                      ),
                      subtitle: const Text('清空个人调频与误选降权记录，恢复出厂排序'),
                      onTap: () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('确认重置用户学习数据？'),
                            content: const Text('将清空本地动态词频和误选惩罚记录，此操作不可撤销。'),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
                              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确认重置')),
                            ],
                          ),
                        );
                        if (ok == true) {
                          bridge.resetLearning();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('已重置本地学习词库')),
                            );
                          }
                        }
                      },
                    ),
                  ],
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
