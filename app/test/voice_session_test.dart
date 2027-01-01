import 'package:boxime_app/models/settings.dart';
import 'package:boxime_app/settings/voice_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('com.boxime.ime/voice');
  const ready = VoiceModelStatus(permissionGranted: true, modelReady: true);
  const settings = VoiceSettings();
  final sessions = <int>[];
  late BoximeVoiceService voice;

  Future<void> emit(int id, String type, [String text = '']) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        MethodCall('voiceEvent', {'type': type, 'session': id, 'text': text}),
      ),
      (_) {},
    );
  }

  setUp(() {
    sessions.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'startListening') {
        sessions.add(call.arguments['session'] as int);
        return true;
      }
      return null;
    });
    voice = BoximeVoiceService(initialStatus: ready);
  });

  tearDown(() {
    voice.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('a later status broadcast cannot silently transfer the recording window', () async {
    final requests = <int?>[];
    const status = {'permissionGranted': true, 'modelReady': true};
    var currentWindow = 12;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getStatus') return {...status, 'window': currentWindow};
      if (call.method == 'startListening') {
        final token = call.arguments['window'] as int?;
        requests.add(token);
        if (token != currentWindow) throw PlatformException(code: 'window');
        return true;
      }
      return null;
    });
    await voice.refreshStatus();
    currentWindow++;
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        MethodCall('voiceStatusChanged', {...status, 'window': currentWindow}),
      ),
      (_) {},
    );
    expect(await voice.startListening(settings), isFalse);
    expect(voice.pending, isFalse);
    expect(voice.isListening, isFalse);
    await voice.refreshStatus();
    expect(await voice.startListening(settings), isTrue);
    expect(requests, [12, 13]);
  });

  test('starting is distinct from recording and cancellation rejects queued transcripts', () async {
    final settingsClient = BoximeVoiceService(initialStatus: ready);
    addTearDown(settingsClient.dispose);
    final commits = <String>[];
    voice.onFinalText = commits.add;
    expect(await voice.startListening(settings), isTrue);
    expect(voice.isListening, isFalse);
    final old = sessions.single;
    await emit(old, 'started');
    expect(voice.isListening, isTrue);
    await emit(old, 'partial', '第一句');
    expect(voice.partialText, '第一句');
    expect(settingsClient.partialText, isEmpty);
    await voice.stopListening(commit: false);
    expect(voice.partialText, isEmpty);
    await voice.startListening(settings);
    await emit(old, 'final', '已取消的内容');
    expect(commits, isEmpty);
    await emit(sessions.last, 'started');
    await voice.stopListening();
    await emit(sessions.last, 'final', '第二句');
    await emit(sessions.last, 'final', '重复回调');
    expect(commits, ['第二句']);
    expect(voice.isListening, isFalse);
  });

  test('review supports unicode correction and continuing without premature commit', () async {
    final commits = <String>[];
    voice.onFinalText = commits.add;
    await voice.startListening(settings);
    await emit(sessions.single, 'started');
    await voice.stopListening(review: true);
    await emit(sessions.single, 'final', '你好👩‍💻');
    expect(commits, isEmpty);
    voice.deleteLastCharacter();
    expect(voice.partialText, '你好');
    await voice.startListening(settings);
    await emit(sessions.last, 'final', '世界');
    expect(commits, ['你好世界']);
  });

  test('no platform cannot report success after download', () async {
    final offline = BoximeVoiceService(bindPlatform: false);
    addTearDown(offline.dispose);
    await offline.downloadModel();
    expect(offline.status.modelReady, isFalse);
    expect(offline.lastError, isNotNull);
    expect(await offline.startListening(settings), isFalse);
  });
}
