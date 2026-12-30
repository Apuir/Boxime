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
          appBar: AppBar(title: const Text('短信验证码')),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              Card(
                child: Column(
                  children: [
                    SwitchListTile.adaptive(
                      key: const Key('sms_code_enable_switch'),
                      title: const Text('自动识别短信验证码'),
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
                      subtitle: Text(_permissionGranted ? '已授权' : '未授权'),
                      trailing: _permissionGranted
                          ? null
                          : OutlinedButton(
                              onPressed: _requestPermission,
                              child: const Text('授权'),
                            ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  FilledButton.tonalIcon(
                    key: const Key('sms_simulate_btn'),
                    onPressed: () async {
                      await widget.smsCodeStore.simulateCode(code: '849206', source: '测试');
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('已模拟验证码 849206')),
                        );
                      }
                    },
                    icon: const Icon(Icons.bolt_rounded, size: 18),
                    label: const Text('模拟验证码'),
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
        );
      },
    );
  }
}
