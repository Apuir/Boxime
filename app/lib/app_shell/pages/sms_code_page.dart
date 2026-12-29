import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../settings/settings_store.dart';
import '../../settings/sms_code_store.dart';

const _setupChannel = MethodChannel('com.boxime.ime/setup');

class SmsCodeSettingsPage extends StatefulWidget {
  final BoximeSettingsStore settingsStore;
  final BoximeSmsCodeStore smsCodeStore;
  final bool initialPermissionGranted;

  const SmsCodeSettingsPage({
    super.key,
    required this.settingsStore,
    required this.smsCodeStore,
    this.initialPermissionGranted = false,
  });

  @override
  State<SmsCodeSettingsPage> createState() => _SmsCodeSettingsPageState();
}

class _SmsCodeSettingsPageState extends State<SmsCodeSettingsPage> {
  late bool _permissionGranted;

  @override
  void initState() {
    super.initState();
    _permissionGranted = widget.initialPermissionGranted;
  }

  Future<void> _requestPermission() async {
    try {
      final granted = await _setupChannel.invokeMethod<bool>('requestSmsPermission') ?? false;
      if (mounted) {
        setState(() => _permissionGranted = granted);
      }
    } on MissingPluginException {
      // Ignore in tests.
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([widget.settingsStore, widget.smsCodeStore]),
      builder: (context, _) {
        final enabled = widget.settingsStore.settings.smsCode.enabled;
        final active = widget.smsCodeStore.activeCode;
        return Scaffold(
          appBar: AppBar(title: const Text('短信验证码快捷填入')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              Card(
                child: Column(
                  children: [
                    SwitchListTile.adaptive(
                      key: const Key('sms_code_enable_switch'),
                      title: const Text('开启短信验证码识别'),
                      subtitle: const Text('收到验证码短信后在候选栏临时浮现，点击一键填入'),
                      value: enabled,
                      onChanged: (v) async {
                        widget.settingsStore.update(
                          (cur) => cur.copyWith(smsCode: cur.smsCode.copyWith(enabled: v)),
                        );
                        if (v && !_permissionGranted) {
                          await _requestPermission();
                        }
                      },
                    ),
                    const Divider(height: 1),
                    ListTile(
                      leading: Icon(
                        _permissionGranted ? Icons.verified_user_outlined : Icons.lock_outline_rounded,
                        color: _permissionGranted ? Colors.green : Theme.of(context).colorScheme.primary,
                      ),
                      title: const Text('短信接收权限'),
                      subtitle: Text(_permissionGranted ? '已授权（小米设备如拦截通知短信需在系统权限开启「通知类短信」）' : '尚未授权，开启此功能需要短信接收权限'),
                      trailing: _permissionGranted
                          ? null
                          : OutlinedButton(
                              onPressed: _requestPermission,
                              child: const Text('去授权'),
                            ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('隐私与安全边界', style: TextStyle(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 8),
                      const Text('• 仅在本地内存中短暂保留 3 分钟，用完即焚。'),
                      const Text('• 严格禁止将验证码写入持久剪贴板历史或上传任何网络。'),
                      const Text('• 支持多格单字符验证码框自动回读校验与逐位降级填入。'),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          FilledButton.tonalIcon(
                            key: const Key('sms_simulate_btn'),
                            onPressed: () async {
                              await widget.smsCodeStore.simulateCode(code: '849206', source: '模拟测试');
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text('已生成临时验证码 849206，切到输入框即可点击填入')),
                                );
                              }
                            },
                            icon: const Icon(Icons.bolt_rounded, size: 18),
                            label: const Text('模拟收到验证码'),
                          ),
                          if (active != null) ...[
                            const SizedBox(width: 8),
                            TextButton(
                              onPressed: widget.smsCodeStore.consume,
                              child: Text('清除 (${active.code})'),
                            ),
                          ],
                        ],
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
