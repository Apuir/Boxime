import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class ModelsPage extends StatefulWidget {
  const ModelsPage({super.key});
  @override
  State<ModelsPage> createState() => _ModelsState();
}

class _ModelsState extends State<ModelsPage> {
  static const channel = MethodChannel('com.boxime.ime/setup');
  Map disk = const {}, runtime = const {};
  Timer? poll;
  bool busy = false;
  String? problem;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void dispose() {
    poll?.cancel();
    super.dispose();
  }

  Future<void> _refresh([String? action]) async {
    if (busy) return;
    poll?.cancel();
    setState(() {
      busy = true;
      problem = null;
    });
    try {
      final changed =
          action == 'retry' ||
          (action != null && await channel.invokeMethod<bool>(action) == true);
      disk =
          await channel.invokeMethod<Map>('modelStatus') ??
          (throw StateError('modelStatus'));
      if (changed &&
          await channel.invokeMethod<bool>('applyModels', disk) != true) {
        throw StateError('applyModels');
      }
      runtime =
          await channel.invokeMethod<Map>('aiStatus') ??
          (throw StateError('aiStatus'));
      if (mounted && runtime['state'] == 'loading') {
        poll = Timer(const Duration(milliseconds: 750), _refresh);
      }
    } on PlatformException catch (e) {
      problem = e.message ?? '操作失败，请检查模型目录或重新加载';
    } catch (_) {
      problem = '无法确认输入引擎状态，请稍后重试';
    } finally {
      if (mounted)
        setState(() {
          busy = false;
        });
    }
  }

  Future<void> _confirm(bool remove) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(remove ? '卸载已导入的模型？' : '回退到上一版？'),
        content: Text(
          remove ? '删除从本页导入的当前及上一版文件。手动部署的模型和个人词库会保留。' : '交换当前和上一版，再重新加载。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(remove ? '卸载' : '回退'),
          ),
        ],
      ),
    );
    if (yes == true && mounted)
      await _refresh(remove ? 'uninstallModel' : 'rollbackModel');
  }

  String _size(Object? bytes) =>
      '${((bytes as num? ?? 0) / 1048576).toStringAsFixed(1)} MiB';

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final neural = disk['nwpInstalled'] == true;
    final lm = disk['lmInstalled'] == true;
    final live = runtime['state'];
    final label = switch (live) {
      'ready' => runtime['backend']?.toString() ?? '已加载',
      'loading' => '正在校验和加载',
      'paused' => '推理已暂停，请重新加载',
      'error' => '模型加载失败',
      'idle' => '未启用神经推理',
      _ => '等待引擎回执',
    };
    final latency = runtime['load_ms'];
    final inference = runtime['last_inference_us'] as num?;
    return Scaffold(
      appBar: AppBar(
        title: const Text('离线模型'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: busy ? null : () => _refresh(),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
          children: [
            if (busy || live == 'loading') const LinearProgressIndicator(),
            Text('输入引擎', style: Theme.of(context).textTheme.titleMedium),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.memory_rounded),
              title: Text(label),
              subtitle: Text(
                [
                  if (runtime['has_static_lm'] == true) '统计模型已启用',
                  if (latency != null) '加载耗时 $latency ms',
                  if (inference != null)
                    '最近推理 ${(inference / 1000).toStringAsFixed(2)} ms',
                  if (live == 'idle' && runtime['has_static_lm'] != true)
                    '使用本地词库和拼音解码',
                  if (live == 'error') '基础输入仍可用。请检查模型格式或回退版本。',
                ].join(' · '),
              ),
            ),
            if (problem != null)
              Text(problem!, style: TextStyle(color: colors.error)),
            const Divider(height: 28),
            Text('本机文件', style: Theme.of(context).textTheme.titleMedium),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('神经模型'),
              subtitle: Text(
                neural
                    ? '${_size(disk['nwpBytes'])} · ${disk['nwpDir']}'
                    : '未发现 manifest.json',
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('统计模型'),
              subtitle: Text(
                lm
                    ? '${_size(disk['lmBytes'])} · ${disk['lmPath']}'
                    : '未发现 daily.bxlm',
              ),
            ),
            if (disk['managed'] == true)
              Text('导入文件共占用 ${_size(disk['managedBytes'])}，含保留的上一版。'),
            const SizedBox(height: 18),
            FilledButton.icon(
              onPressed: busy ? null : () => _refresh('importModel'),
              icon: const Icon(Icons.folder_open),
              label: Text(disk['managed'] == true ? '从文件夹更新' : '从文件夹导入'),
            ),
            const SizedBox(height: 10),
            const Text(
              '选择含 manifest.json、词表和 ONNX 权重的模型目录，也可单独导入 daily.bxlm。请只使用可信来源。导入会核对清单和权重校验值。',
            ),
            if (neural || lm || problem != null)
              TextButton(
                onPressed: busy ? null : () => _refresh('retry'),
                child: const Text('重新加载'),
              ),
            if (disk['rollback'] == true)
              TextButton(
                onPressed: busy ? null : () => _confirm(false),
                child: const Text('回退到上一版'),
              ),
            if (disk['managed'] == true)
              TextButton(
                onPressed: busy ? null : () => _confirm(true),
                child: Text('卸载导入的模型', style: TextStyle(color: colors.error)),
              ),
          ],
        ),
      ),
    );
  }
}
