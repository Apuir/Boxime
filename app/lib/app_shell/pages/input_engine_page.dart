import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ffi/boxime_ffi.dart';
import '../../models/settings.dart';
import '../../settings/scheme_store.dart';
import '../../settings/settings_store.dart';
import 'scheme_manager_page.dart';
import 'shuangpin_tile.dart';

class InputEngineSettingsPage extends StatelessWidget {
  final BoximeSettingsStore store;
  final BoximeBridge bridge;
  final BoximeSchemeStore? schemeStore;
  final bool nwpInstalled;
  final String nwpDir;
  final int nwpBytes;
  final bool lmInstalled;
  final int lmBytes;
  final Future<void> Function()? onRefreshStatus;

  const InputEngineSettingsPage({
    super.key,
    required this.store,
    required this.bridge,
    this.schemeStore,
    this.nwpInstalled = false,
    this.nwpDir = '',
    this.nwpBytes = 0,
    this.lmInstalled = false,
    this.lmBytes = 0,
    this.onRefreshStatus,
  });

  String _mb(int bytes) =>
      bytes <= 0 ? '0 MB' : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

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
          appBar: AppBar(title: const Text('输入与引擎')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              _Title('输入行为'),
              Card(
                child: Column(
                  children: [
                    ShuangpinTile(
                      value: b.shuangpin,
                      bridge: bridge,
                      onChanged: (value) => updateBehavior((c) => c.copyWith(shuangpin: value)),
                    ),
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('上屏预览', style: TextStyle(fontWeight: FontWeight.w600)),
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
                      title: const Text('切换时保留未上屏内容'),
                      value: b.commitOnSwitch,
                      onChanged: (v) => updateBehavior((c) => c.copyWith(commitOnSwitch: v)),
                    ),
                    const Divider(height: 1),
                    SwitchListTile.adaptive(
                      title: const Text('回车跟随输入框动作'),
                      value: b.enterFollowsEditorAction,
                      onChanged: (v) =>
                          updateBehavior((c) => c.copyWith(enterFollowsEditorAction: v)),
                    ),
                    const Divider(height: 1),
                    SwitchListTile.adaptive(
                      title: const Text('半角标点'),
                      value: b.halfWidthPunctuation,
                      onChanged: (v) =>
                          updateBehavior((c) => c.copyWith(halfWidthPunctuation: v)),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _Title('候选词'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          const Text('字号', style: TextStyle(fontWeight: FontWeight.w600)),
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
                        title: const Text('表情输入'),
                        value: b.enableEmojiCandidates,
                        onChanged: (v) =>
                            updateBehavior((c) => c.copyWith(enableEmojiCandidates: v)),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('候选预测'),
                        value: b.enablePrediction,
                        onChanged: (v) =>
                            updateBehavior((c) => c.copyWith(enablePrediction: v)),
                      ),
                      if (b.enablePrediction) ...[
                        Row(
                          children: [
                            const Text('停顿联想延迟', style: TextStyle(fontWeight: FontWeight.w600)),
                            const Spacer(),
                            Text(
                              b.idlePredictionDelayMs == 0
                                  ? '即时'
                                  : '${b.idlePredictionDelayMs} ms',
                            ),
                          ],
                        ),
                        Slider(
                          value: b.idlePredictionDelayMs.clamp(0, 1200).toDouble(),
                          min: 0,
                          max: 1200,
                          divisions: 24,
                          onChanged: (v) => updateBehavior(
                            (c) => c.copyWith(idlePredictionDelayMs: v.round()),
                          ),
                        ),
                      ],
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('候选注释'),
                        value: b.showCandidateComment,
                        onChanged: (v) =>
                            updateBehavior((c) => c.copyWith(showCandidateComment: v)),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('候选序号'),
                        value: b.showCandidateIndex,
                        onChanged: (v) => updateBehavior((c) => c.copyWith(showCandidateIndex: v)),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('候选边框'),
                        value: b.showCandidateBorder,
                        onChanged: (v) =>
                            updateBehavior((c) => c.copyWith(showCandidateBorder: v)),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              _Title('拼音与模糊音'),
              Card(
                child: Column(
                  children: [
                    SwitchListTile.adaptive(
                      title: const Text('首字母简拼'),
                      value: b.enableAbbreviation,
                      onChanged: (v) => updateBehavior((c) => c.copyWith(enableAbbreviation: v)),
                    ),
                    const Divider(height: 1),
                    SwitchListTile.adaptive(
                      title: const Text('26 键纠错'),
                      value: b.enableTypoCorrection,
                      onChanged: (v) =>
                          updateBehavior((c) => c.copyWith(enableTypoCorrection: v)),
                    ),
                    const Divider(height: 1),
                    SwitchListTile.adaptive(
                      title: const Text('模糊音'),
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
                            label: const Text('zh / z'),
                            selected: b.fuzzyZhZ,
                            onSelected: (v) => updateBehavior((c) => c.copyWith(fuzzyZhZ: v)),
                          ),
                          FilterChip(
                            label: const Text('ch / c'),
                            selected: b.fuzzyChC,
                            onSelected: (v) => updateBehavior((c) => c.copyWith(fuzzyChC: v)),
                          ),
                          FilterChip(
                            label: const Text('sh / s'),
                            selected: b.fuzzyShS,
                            onSelected: (v) => updateBehavior((c) => c.copyWith(fuzzyShS: v)),
                          ),
                          FilterChip(
                            label: const Text('an / ang'),
                            selected: b.fuzzyAnAng,
                            onSelected: (v) => updateBehavior((c) => c.copyWith(fuzzyAnAng: v)),
                          ),
                          FilterChip(
                            label: const Text('en / eng'),
                            selected: b.fuzzyEnEng,
                            onSelected: (v) => updateBehavior((c) => c.copyWith(fuzzyEnEng: v)),
                          ),
                          FilterChip(
                            label: const Text('in / ing'),
                            selected: b.fuzzyInIng,
                            onSelected: (v) => updateBehavior((c) => c.copyWith(fuzzyInIng: v)),
                          ),
                          FilterChip(
                            label: const Text('n / l'),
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
              _Title('语言模型'),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      leading: Icon(
                        nwpInstalled ? Icons.memory_rounded : Icons.memory_outlined,
                        color: nwpInstalled ? Theme.of(context).colorScheme.primary : null,
                      ),
                      title: Text(nwpInstalled ? '神经模型 (${_mb(nwpBytes)})' : '神经模型未安装'),
                      subtitle: Text(nwpDir.isEmpty ? 'model/ctx/ 或 model/nwp/' : nwpDir),
                      trailing: onRefreshStatus == null
                          ? null
                          : IconButton(
                              tooltip: '刷新',
                              onPressed: onRefreshStatus,
                              icon: const Icon(Icons.refresh_rounded),
                            ),
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: Icon(
                        lmInstalled ? Icons.auto_stories_rounded : Icons.auto_stories_outlined,
                        color: lmInstalled ? Theme.of(context).colorScheme.primary : null,
                      ),
                      title: Text(lmInstalled ? '统计模型 (${_mb(lmBytes)})' : '统计模型未安装'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              _Title('方案与学习'),
              Card(
                child: Column(
                  children: [
                    ListTile(
                      key: const Key('engine_manage_schemes_tile'),
                      leading: const Icon(Icons.folder_special_outlined),
                      title: const Text('Rime 方案管理'),
                      subtitle: schemeStore != null
                          ? Text(schemeStore!.status.activeSchemeName)
                          : null,
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () {
                        final st = schemeStore ?? BoximeSchemeStore(bindPlatform: false);
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => SchemeManagerPage(schemeStore: st),
                          ),
                        );
                      },
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: Icon(Icons.cleaning_services_outlined, color: Theme.of(context).colorScheme.error),
                      title: Text(
                        '重置用户词频',
                        style: TextStyle(color: Theme.of(context).colorScheme.error),
                      ),
                      onTap: () async {
                        final ok = await showDialog<bool>(
                          context: context,
                          builder: (ctx) => AlertDialog(
                            title: const Text('重置用户词频？'),
                            content: const Text('将清除学习记录、上下文词频和自动合成词。手动添加的词条会保留。'),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
                              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('重置')),
                            ],
                          ),
                        );
                        if (ok == true) {
                          var cleared = false;
                          try {
                            cleared = await const MethodChannel('com.boxime.ime/setup')
                                .invokeMethod<bool>('resetLearning') == true;
                          } on PlatformException {
                            cleared = false;
                          } on MissingPluginException {
                            cleared = false;
                          }
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(cleared ? '已重置' : '重置失败，请检查输入引擎后重试')),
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
