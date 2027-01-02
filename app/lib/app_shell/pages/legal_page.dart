import 'package:flutter/material.dart';

class LegalNoticePage extends StatelessWidget {
  const LegalNoticePage({super.key});

  void _showComponentLicenses(BuildContext context) {
    showLicensePage(
      context: context,
      applicationName: '纸箱输入法',
      applicationVersion: '1.0.1',
      applicationLegalese: 'Boxime 原创代码以 Apache License 2.0 授权。\n'
          '内置词库与第三方组件的署名及许可全文见项目仓库的 '
          'THIRD_PARTY_NOTICES.md 与 licenses/ 目录。',
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('隐私与许可说明')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          const _SectionTitle('数据处理'),
          const _TextCard(
            '纸箱输入法在本机处理按键和候选。普通输入时可在本机学习选词和前文搭配。'
            '可在「个人词库」删除词条，或在「输入与引擎」重置用户词频。',
          ),
          const _TextCard(
            '密码框仅直接输入。无痕输入和禁止个性化的输入框会暂停个人学习、上下文联想和剪贴板自动记录。'
            '可在「隐私与无痕输入」按应用包名开启。接收文字的应用仍可保存内容。',
          ),
          const _TextCard(
            '导出的备份未加密。个人词库可包含词频和前文，方案文件可包含自定义词典。'
            '请妥善选择保存位置，云盘可能同步这些文件。备份不含剪贴板历史。',
          ),
          const _TextCard(
            '剪贴板历史开启时，普通文本可在键盘上快捷粘贴，2 分钟后提示消失。系统标为敏感的内容会被跳过。'
            '开启验证码识别后，复制的验证码短信和 4–8 位数字只用于临时填入。\n'
            '验证码识别默认关闭，仅在开启并授权后读取新短信，提取的验证码只在内存中保留最长 '
            '3 分钟，不写入剪贴板历史或磁盘。语音在本机离线识别，录音不会上传。'
            '语音模型可从本地导入，主动下载时会访问 GitHub。',
          ),
          const SizedBox(height: 16),
          const _SectionTitle('手写识别与 Google ML Kit'),
          const _TextCard(
            '离线笔画找字使用本机笔画词典，无需 Google 服务。'
            '自由手写使用 Google ML Kit Digital Ink Recognition，在设备端识别。'
            '手写模型可能通过 Google Play 服务下载。'
            '根据 Google ML Kit 服务条款，ML Kit 可能联系 Google 服务器获取更新与兼容信息，'
            '并发送 API 性能与使用情况的指标数据。无 Google Play 服务的设备可能无法使用自由手写。',
          ),
          const SizedBox(height: 16),
          const _SectionTitle('权限'),
          const _TextCard(
            '短信：可选验证码识别（默认关闭）。麦克风：仅语音输入时使用。\n'
            '网络：下载语音模型及 ML Kit 所需通信。振动：按键反馈。\n'
            '网络状态、唤醒锁等其余权限由 AndroidX / WorkManager / ML Kit 依赖合并引入，'
            '用于模型下载与任务调度。',
          ),
          const SizedBox(height: 16),
          const _SectionTitle('开源许可'),
          const _TextCard(
            'Boxime 原创代码：Apache License 2.0。\n'
            '万象拼音 v18.4.3（amzxyz）：CC BY 4.0，已为适配内置词库调整九键方案配置。\n'
            'OpenCC、sherpa-onnx 及部分 Android 依赖：Apache-2.0。\n'
            'ONNX Runtime：MIT。Flutter / Dart：BSD-3-Clause。\n'
            'Material Icons：CC BY 4.0。\n'
            'Google ML Kit Digital Ink Recognition 与 Qualcomm QNN 运行时为专有组件，'
            '适用各自条款，不适用 Boxime 的开源许可。\n'
            '完整第三方声明与许可文本见项目仓库的 THIRD_PARTY_NOTICES.md、PRIVACY.md 与 licenses/ 目录。',
          ),
          Card(
            child: ListTile(
              key: const Key('legal_flutter_licenses_tile'),
              leading: const Icon(Icons.description_outlined),
              title: const Text('Flutter 与 Dart 组件许可'),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => _showComponentLicenses(context),
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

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

class _TextCard extends StatelessWidget {
  final String text;
  const _TextCard(this.text);

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Text(text, style: const TextStyle(height: 1.5)),
      ),
    );
  }
}
