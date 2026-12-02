import 'package:flutter/material.dart';

import 'neural_voices.dart';
import 'note_log_sheet.dart';
import 'prefs.dart';
import 'problem_report.dart' show deviceName;
import 'speech_service.dart';
import 'ui.dart' show sheetMotion;
import 'voice_log.dart';

/// About > Voice log: turn it on, see what it says so far, share it as a
/// file (to whoever is helping with a voice that lags or goes wrong), or
/// clear it. Nothing is sent from the app.
Future<void> showVoiceLog(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      sheetAnimationStyle: sheetMotion(context),
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const VoiceLogSheet(),
    );

/// The lines at the top of a shared log: the app, the phone and the voice.
Future<List<String>> voiceLogHeader() async {
  const svc = SpeechService();
  final version = await svc.appVersion() ?? '';
  final device = await svc.deviceInfo();
  final engine = ListeningPrefs.loaded?.engineId;
  final d = await svc.phoneDetails(engine: engine);
  final bits = d['is64'] == null ? '' : (d['is64'] == true ? '64 位应用' : '32 位应用');
  return [
    '应用：读给我看 $version${bits.isEmpty ? '' : '（$bits）'}',
    if (device != null)
      '手机：${deviceName(device)}，Android ${device.android}${device.sdk > 0 ? '（API ${device.sdk}）' : ''}',
    [
      if (d['memoryMb'] != null) '内存 ${d['memoryMb']} MB（分享时剩余 ${d['freeMb'] ?? '?'} MB）',
      if (d['lowRam'] == true) '低内存手机',
      if (d['cores'] != null) '${d['cores']} 核',
      if (d['abis'] != null) 'CPU ${d['abis']}',
      if (d['powerSave'] == true) '省电模式已开启',
    ].join('，'),
    if (ListeningPrefs.loaded?.paletteId case final theme?) '主题：$theme',
    // What each natural voice's speed test measured on this phone (seconds
    // of speech made per second of work; below 1 it cannot keep up).
    if (_speedTests() case final tests when tests.isNotEmpty) '已测自然语音：$tests',
    '语音引擎：${engine ?? '手机默认'}${d['engineVersion'] is String && (d['engineVersion'] as String).isNotEmpty ? ' ${d['engineVersion']}' : ''}',
  ].where((l) => l.isNotEmpty).toList();
}

String _speedTests() {
  try {
    final voices = NeuralVoices.instance;
    final seen = <String>{};
    return [
      for (final v in voices.installedVoices)
        if (seen.add(v.modelId))
          if (voices.speedOf(v) case final s?) '${v.modelId} ${s.toStringAsFixed(2)}${String.fromCharCode(0xD7)}',
    ].join(', ');
  } on Object {
    return '';
  }
}

class VoiceLogSheet extends StatelessWidget {
  const VoiceLogSheet({super.key});

  @override
  Widget build(BuildContext context) => NoteLogSheet(
        log: VoiceLog.instance,
        title: '语音日志',
        intro: '用于音色迟缓、中断或出错的情况。开启期间，读给我看 会记录音色启动需要多久、'
            '这台手机在各个速度下跟不跟得上、每一次空档和错误，连同手机和音色的信息。'
            '绝不记录书中的文字或书名。像平常一样阅读，然后把文件分享给帮你排查的人。'
            '它不会让朗读变慢。',
        switchTitle: '记录语音日志',
        onWords: '开启：记录朗读过程',
        summary: voiceLogSummary,
        text: voiceLogText,
        header: voiceLogHeader,
      );
}
