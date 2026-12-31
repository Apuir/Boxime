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

class _SmsCodeSettingsPageState extends State<SmsCodeSettingsPage> with WidgetsBindingObserver {
  String _brand = '';
  late bool _permissionGranted;

  @override
  void initState() {
    super.initState();
    _permissionGranted = widget.initialPermissionGranted;
    WidgetsBinding.instance.addObserver(this);
    _refreshStatus();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refreshStatus();
  }

  Future<void> _refreshStatus() async {
    try {
      final status = await _setupChannel.invokeMapMethod<String, Object?>('getSmsStatus');
      if (!mounted || status == null) return;
      setState(() {
        _permissionGranted = status['granted'] == true;
        _brand = status['brand']?.toString().toLowerCase() ?? '';
      });
    } on MissingPluginException {
      // The desktop preview has no SMS receiver.
    }
  }

  String get _deliveryNote => switch (_brand) {
        'huawei' || 'honor' => '部分机型的“验证码安全保护”会限制第三方应用接收短信。',
        'oppo' || 'oneplus' || 'realme' => '部分系统会保护验证码短信，只向系统短信应用提供内容。',
        'vivo' || 'iqoo' => '部分机型开启“验证码保护”后，第三方应用收不到验证码。',
        'xiaomi' || 'redmi' || 'poco' => '请在应用权限中确认短信权限。系统也可能单独限制通知类短信。',
        _ => '系统可能延迟或限制第三方应用接收验证码短信。',
      };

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
                          persistImmediately: true,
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
                      trailing: _permissionGranted || !enabled
                          ? null
                          : OutlinedButton(
                              onPressed: _requestPermission,
                              child: const Text('授权'),
                            ),
                    ),
                  ],
                ),
              ),
              if (enabled)
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('没有出现验证码？', style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 6),
                        Text(_deliveryNote),
                        const SizedBox(height: 6),
                        Text(widget.settingsStore.settings.clipboard.enabled
                            ? '可在短信应用中复制验证码或整条短信，回到键盘点“填入”。复制的 4–8 位数字仅临时显示，不存入历史。'
                            : '如需从复制的短信中提取验证码，请先开启剪贴板历史。'),
                        TextButton(
                          onPressed: () => _setupChannel.invokeMethod<void>('openAppSettings'),
                          child: const Text('查看系统应用权限'),
                        ),
                      ],
                    ),
                  ),
                ),
              const SizedBox(height: 16),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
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
