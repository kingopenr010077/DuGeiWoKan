import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;

import 'speech_service.dart';

/// The 17 offline voices 讯飞有声 keeps inside it, made on the phone with no
/// network: libmsc.so and its .jet resources travel in the APK (the pieces
/// 小佩朗读 uses). They are listed here so the picker can show them even
/// before the phone has been asked whether this build carries them (the
/// 32-bit build does not); [IflyOffline.load] asks once.
class IflyVoice {
  const IflyVoice(this.vcn, this.label, this.hint);

  /// The engine's own name for the speaker.
  final String vcn;

  /// The name people know it by.
  final String label;

  /// How it sounds, in a word.
  final String hint;

  /// What is kept in preferences: "ifly:xiaopei".
  String get voiceName => '$iflyPrefix$vcn';
}

/// What a 讯飞 voice's name starts with in the choices.
const iflyPrefix = 'ifly:';

/// The voices, as the engine lists them.
const iflyCatalog = <IflyVoice>[
  IflyVoice('xiaopei', '小佩', '中英混读 · 女声'),
  IflyVoice('xiaoxi', '水哥', '小说演播 · 男声'),
  IflyVoice('xiaoyuan', '小媛', '新闻 · 文章 · 女声'),
  IflyVoice('xiaozhang', '刚哥', '新闻 · 文章 · 男声'),
  IflyVoice('xiaoshi', '小师', '通用播报 · 女声'),
  IflyVoice('xiaofang', '芳芳', '清亮女声 · 通用'),
  IflyVoice('xiaoyan', '燕子', '新闻 · 文章 · 女声'),
  IflyVoice('xiaofeng', '晓峰', '新闻播报 · 男声'),
  IflyVoice('xiaoxue', '小雪', '小说 · 文章 · 女声'),
  IflyVoice('xiaoqian', '晓倩', '东北方言 · 女声'),
  IflyVoice('xiaorong', '晓蓉', '通用播报 · 女声'),
  IflyVoice('xiaokun', '小坤', '河南方言 · 女声'),
  IflyVoice('xiaoying', '小莹', '陕西方言 · 女声'),
  IflyVoice('yiping', '一平', '新闻播报 · 女声'),
  IflyVoice('xiaoai_Novel', '小爱', '小说演播 · 女声'),
  IflyVoice('yuanye', '原野', '浑厚男声 · 通用'),
  IflyVoice('yezi', '叶子', '温柔女声 · 通用'),
];

bool isIflyVoice(String? name) => name != null && name.startsWith(iflyPrefix);

IflyVoice? iflyVoiceFor(String? name) {
  if (!isIflyVoice(name)) return null;
  final vcn = name!.substring(iflyPrefix.length);
  for (final v in iflyCatalog) {
    if (v.vcn == vcn) return v;
  }
  return null;
}

/// The 讯飞 voices this build can speak with: asked of the native side once,
/// because the 32-bit APK ships neither the engine nor its resources.
class IflyOffline {
  IflyOffline._();

  static final instance = IflyOffline._();

  static const _svc = SpeechService();

  bool loaded = false;

  /// True when the engine loaded and its resources are in this install.
  bool get available => loaded && _available;

  /// Why the voices are not there (the 32-bit build, or the engine not
  /// loading), for the About page to show as it is.
  String? error;

  bool _available = false;
  Future<void>? _loading;

  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final list = await _svc.iflyVoices();
      _available = list.isNotEmpty;
      if (!_available) error = '这版安装包没有内置讯飞离线引擎。';
    } on PlatformException catch (e) {
      _available = false;
      error = e.message ?? e.code;
    } on Object catch (e) {
      _available = false;
      error = '$e';
    } finally {
      loaded = true;
    }
  }

  /// The voices to show, or none when this build has no offline engine.
  List<IflyVoice> get voices => available ? iflyCatalog : const [];

  /// One sentence, made offline, as a WAV the player can take: the same
  /// answer the phone's speech engine and the natural voices give.
  Future<Map<String, Object?>> synthesise({
    required IflyVoice voice,
    required String text,
    required double speed,
    required String outDir,
  }) async {
    final raw = await _svc.iflySynthesise(
      text: text,
      vcn: voice.vcn,
      speed: speed,
      out: '$outDir/ifly-${voice.vcn}-${DateTime.now().microsecondsSinceEpoch}.wav',
    );
    if (raw == null) throw Exception('iflySynthesise returned nothing');
    return raw;
  }

  /// Stop the sentence being made.
  Future<void> cancel() => _svc.iflyCancel();
}

/// For tests and logs: what the picker calls a 讯飞 voice.
@visibleForTesting
String iflyDisplayName(IflyVoice v) => '${v.label} · 讯飞离线';
