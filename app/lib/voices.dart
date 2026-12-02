import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'cloud_voices.dart';
import 'eleven_labs.dart';
import 'ifly_offline.dart';
import 'neural_voices.dart';
import 'speech_service.dart';

/// One system voice, with the names people actually read.
class VoiceInfo {
  const VoiceInfo({
    required this.name,
    required this.locale,
    required this.quality,
    required this.networkRequired,
    required this.installed,
  });

  final String name;

  /// BCP-47-ish: "en-US", "bn-IN", or "en_US" from older platforms.
  final String locale;
  final int quality;
  final bool networkRequired;
  final bool installed;

  String get language => locale.split(RegExp('[-_]')).first.toLowerCase();

  String get region {
    final parts = locale.split(RegExp('[-_]'));
    return parts.length > 1 ? parts[1].toUpperCase() : '';
  }

  /// "English (UK)".
  String get languageLabel {
    final lang = languageName(language);
    final r = regionLabel(region);
    return r.isEmpty ? lang : '$lang ($r)';
  }

  /// Google's "bn-IN-language": not a speaker of its own but whichever of
  /// that language's voices is chosen in Google's settings, so the same
  /// speaker listed twice.
  bool get isAlias => name.toLowerCase().endsWith('-language');

  /// Google voice names carry a short variant code: en-us-x-iob-local.
  String get variant {
    final m = RegExp(r'-x-([a-z0-9]+)', caseSensitive: false).firstMatch(name);
    if (m != null) return m.group(1)!.toUpperCase();
    if (name.toLowerCase().endsWith('-language')) return 'Default';
    return name;
  }

  Map<String, Object?> toMap() => {
        'name': name,
        'locale': locale,
        'quality': quality,
        'networkRequired': networkRequired,
        'installed': installed,
      };

  static VoiceInfo fromMap(Map<String, Object?> m) => VoiceInfo(
        name: m['name'] as String? ?? '',
        locale: m['locale'] as String? ?? '',
        quality: m['quality'] as int? ?? 0,
        networkRequired: m['networkRequired'] == true,
        installed: m['installed'] != false,
      );
}

/// Engines and their voices, loaded once per app run and shared by every
/// reader. Opening a book used to re-list engines and voices from scratch,
/// which is the delay before the voice chip filled in.
class VoiceCatalog extends ChangeNotifier {
  VoiceCatalog._();

  static final instance = VoiceCatalog._();

  static const _svc = SpeechService();

  List<Map<String, String>> engines = const [];
  String? engineId;
  List<VoiceInfo> voices = const [];
  String? error;
  bool loaded = false;

  Future<void>? _loading;

  Future<void> ensureLoaded() => _loading ??= _load();

  Future<void> _load() async {
    try {
      // Natural voices are listed from their catalog: read it first, so a
      // book's natural voice is there when the list says it has loaded.
      await NeuralVoices.instance.ready;
      await IflyOffline.instance.load();
      engines = await _svc.engines();
      engineId ??= engines.isNotEmpty ? engines.first['name'] : null;
      await _loadVoices();
    } on PlatformException catch (e) {
      error = e.message ?? e.code;
    } on MissingPluginException {
      error = '没有语音引擎';
    } finally {
      loaded = true;
      notifyListeners();
    }
  }

  Future<void> _loadVoices() async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final list = await _svc.voices(engineId);
        if (list.isEmpty && attempt < 2) {
          // Some engines report no voices for a moment after binding.
          await Future<void>.delayed(const Duration(milliseconds: 500));
          continue;
        }
        voices = [for (final v in list) VoiceInfo.fromMap(v)];
        error = null;
        return;
      } on PlatformException catch (e) {
        error = e.message ?? e.code;
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
  }

  /// The phone's voices and the natural voices downloaded to it that can
  /// read here (a Kokoro voice only once this phone's test shows it keeps up).
  List<VoiceInfo> get all => [
        ...voices,
        for (final v in NeuralVoices.instance.readableVoices)
          VoiceInfo(name: v.voiceName, locale: v.locale, quality: 500, networkRequired: false, installed: true),
        // The 讯飞 offline voices this build carries (ifly_offline.dart).
        for (final v in IflyOffline.instance.voices)
          VoiceInfo(name: v.voiceName, locale: 'zh-CN', quality: 500, networkRequired: false, installed: true),
      ];

  /// A natural voice was downloaded or removed.
  void neuralChanged() => notifyListeners();

  Future<void> switchEngine(String id) async {
    if (id == engineId) return;
    engineId = id;
    voices = const [];
    notifyListeners();
    await _loadVoices();
    notifyListeners();
  }

  VoiceInfo? byName(String? name) {
    if (name == null) return null;
    for (final v in all) {
      if (v.name == name) return v;
    }
    // An ElevenLabs voice: listed apart (the picker's own row), found here
    // so the voice in use shows as chosen.
    final eleven = ElevenLabs.instance.byVoiceName(name);
    if (eleven != null) {
      return VoiceInfo(
          name: eleven.voiceName,
          locale: eleven.language.isEmpty ? 'en' : eleven.language,
          quality: 500,
          networkRequired: true,
          installed: true);
    }
    final ifly = iflyVoiceFor(name);
    if (ifly != null) {
      return VoiceInfo(name: ifly.voiceName, locale: 'zh-CN', quality: 500, networkRequired: false, installed: true);
    }
    final cloud = CloudVoices.instance.byVoiceName(name);
    if (cloud != null) {
      return VoiceInfo(
          name: cloud.voiceName,
          locale: cloud.language.isEmpty ? 'en' : cloud.language,
          quality: 500,
          networkRequired: true,
          installed: true);
    }
    return null;
  }

  /// The voice to use for [language] when the user has not chosen one: a
  /// speaker of its own, so it is one the list can show as chosen. With no
  /// voice for [language] on the phone, one for [voiceLanguageFor].
  ///
  /// None for a language with letters of its own (Bengali, Hindi, Arabic…)
  /// when no voice here reads them: an English voice handed Bengali text
  /// says nothing, or stalls, and the reader is better told there is no
  /// Bengali voice, and where to get one.
  VoiceInfo? bestFor(String language) {
    final pick = SpeechService.pickVoice(
      [for (final v in _withoutAliases(voices)) v.toMap()],
      voiceLanguageFor(language),
      preferRegion: PlatformDispatcher.instance.locale.countryCode,
    );
    final v = pick == null ? null : byName(pick['name'] as String?);
    if (v != null && !readsLettersOf(v.language, language)) return null;
    return v;
  }

  /// The script each language is written in, for those not in Latin letters.
  static const _scripts = {
    'bn': 'beng', 'as': 'beng',
    'hi': 'deva', 'mr': 'deva', 'ne': 'deva', 'sa': 'deva',
    'gu': 'gujr', 'pa': 'guru', 'or': 'orya', 'ta': 'taml', 'te': 'telu', 'kn': 'knda', 'ml': 'mlym',
    'si': 'sinh', 'th': 'thai', 'lo': 'laoo', 'km': 'khmr', 'my': 'mymr', 'ka': 'geor', 'hy': 'armn',
    'am': 'ethi', 'he': 'hebr', 'yi': 'hebr', 'el': 'grek',
    'ar': 'arab', 'fa': 'arab', 'ur': 'arab', 'ps': 'arab',
    'ru': 'cyrl', 'uk': 'cyrl', 'be': 'cyrl', 'bg': 'cyrl', 'sr': 'cyrl', 'mk': 'cyrl', 'kk': 'cyrl',
    'zh': 'hani', 'ja': 'jpan', 'ko': 'kore',
  };

  static String _script(String language) => _scripts[language] ?? 'latn';

  /// Whether [language] has letters of its own, not Latin ones.
  static bool ownLetters(String language) => _script(language) != 'latn';

  /// Why a [language] book cannot be read aloud here, or null: no voice
  /// (of the phone's engine, or natural) reads its letters.
  String? noVoiceFor(String language, String? voiceName) {
    if (!loaded || !ownLetters(language) || isNeural(voiceName) || isEleven(voiceName) || isCloud(voiceName)) return null;
    final v = byName(voiceName);
    if (v != null && readsLettersOf(v.language, language)) return null;
    final name = languageName(language);
    return '这个语音引擎里没有$name音色。请在“音色”里另选一个：换个语音引擎可能有，'
        '或者在手机的语音设置里下载$name。';
  }

  /// Whether a [voice] language voice can read a [language] book: its own
  /// language, its relative ([relatedLanguage]), the same letters, or any
  /// voice for a book in Latin letters.
  static bool readsLettersOf(String voice, String language) =>
      voice == language ||
      relatedLanguage[language] == voice ||
      _script(language) == 'latn' ||
      _script(voice) == _script(language);

  /// Another speech engine on the phone that has a voice installed for
  /// [language], when this one has none: Samsung's has no Bengali, Google's
  /// does. Asked once an engine and language.
  Future<({String id, String label})?> otherEngineFor(String language) async {
    for (final e in engines) {
      final id = e['name'];
      if (id == null || id == engineId) continue;
      final key = '$id/$language';
      final known = _otherHas[key];
      final has = known ??
          (_otherHas[key] = await () async {
            try {
              final list = await _svc.voices(id);
              return list.any((v) =>
                  (v['locale'] as String? ?? '').toLowerCase().startsWith(language) && v['installed'] != false);
            } on Object {
              return false;
            }
          }());
      if (has) return (id: id, label: (e['label'] ?? '').isEmpty ? id : e['label']!);
    }
    return null;
  }

  final _otherHas = <String, bool>{};

  /// Languages read in a related language's voice when the phone has none
  /// of their own: Ukrainian, Belarusian, Bulgarian, Serbian and Macedonian
  /// in a Russian one (Slavic, and Cyrillic), Urdu in a Hindi one (one spoken
  /// language in two scripts), Persian in an Arabic one (the same script).
  static const relatedLanguage = {
    'uk': 'ru',
    'be': 'ru',
    'bg': 'ru',
    'sr': 'ru',
    'mk': 'ru',
    'ur': 'hi',
    'fa': 'ar',
  };

  /// The language whose voices read a [language] book on this phone: its
  /// own; else a related one ([relatedLanguage]); else the phone's own
  /// language, rather than whichever voice ranks best, English as often as
  /// not; else [language] (any voice will have to do).
  String voiceLanguageFor(String language) {
    bool has(String l) => voices.any((v) => v.language == l);
    if (has(language)) return language;
    final near = relatedLanguage[language];
    if (near != null && has(near)) return near;
    // In the same letters (Marathi in a Hindi voice, both Devanagari).
    if (ownLetters(language)) {
      final same = voices.where((v) => _script(v.language) == _script(language)).firstOrNull;
      if (same != null) return same.language;
    }
    final own = (phoneLanguage ?? PlatformDispatcher.instance.locale.languageCode).toLowerCase();
    // Only a voice that can read its letters: not English for Bengali.
    return has(own) && readsLettersOf(own, language) ? own : language;
  }

  /// The phone's own language, in tests.
  @visibleForTesting
  String? phoneLanguage;

  /// [list] without the aliases of a region that has its speakers listed;
  /// [keep] stays even so (the voice in use).
  static List<VoiceInfo> _withoutAliases(List<VoiceInfo> list, {String? keep}) {
    final named = {
      for (final v in list)
        if (!v.isAlias) '${v.language}-${v.region}',
    };
    return [
      for (final v in list)
        if (!v.isAlias || v.name == keep || !named.contains('${v.language}-${v.region}')) v,
    ];
  }

  /// Voices for [language], installed and offline first, then by quality.
  /// [keep] is listed even when it would be left out as an alias, so the
  /// voice in use always has its row.
  List<VoiceInfo> forLanguage(String language, {String? keep}) {
    final list = _withoutAliases([
      for (final v in all)
        if (v.language == language) v,
    ], keep: keep);
    int score(VoiceInfo v) =>
        (v.installed ? 4000 : 0) +
        (v.networkRequired ? 0 : 2000) +
        v.quality;
    // Google lists most voices twice, an offline and an online copy of the
    // same speaker. Show each speaker once, the offline copy when there is one.
    final best = <String, VoiceInfo>{};
    for (final v in list) {
      final key = '${v.region}/${v.variant}';
      final have = best[key];
      if (have == null || score(v) > score(have)) best[key] = v;
    }
    final unique = best.values.toList()
      ..sort((a, b) {
        final r = a.region.compareTo(b.region);
        if (r != 0) return r;
        // Natural voices first: someone downloaded them to use them.
        final n = (isNeural(b.name) ? 1 : 0) - (isNeural(a.name) ? 1 : 0);
        if (n != 0) return n;
        if (a.variant == 'Default') return -1;
        if (b.variant == 'Default') return 1;
        return a.variant.compareTo(b.variant);
      });
    return unique;
  }

  /// A name people can read. Google's voices are only told apart by codes
  /// ("IOL", "SFG"), so those become "Voice 1", "语音 2" in their region;
  /// the engine's default stays "Default voice", and an engine that already
  /// names its voices keeps those names.
  String friendlyName(VoiceInfo v) {
    final ifly = iflyVoiceFor(v.name);
    if (ifly != null) return '${ifly.label} · 讯飞离线';
    final natural = neuralVoiceFor(v.name);
    if (natural != null) return naturalName(natural);
    final eleven = ElevenLabs.instance.byVoiceName(v.name);
    if (eleven != null) return '${eleven.name} · ElevenLabs';
    final cloud = CloudVoices.instance.byVoiceName(v.name);
    if (cloud != null) return '${cloud.name} · ${cloud.service.label}';
    if (v.variant == 'Default') return '默认音色';
    if (!RegExp(r'^[A-Z0-9]{2,5}$').hasMatch(v.variant)) return v.variant;
    final same = [
      for (final x in forLanguage(v.language))
        if (x.region == v.region && RegExp(r'^[A-Z0-9]{2,5}$').hasMatch(x.variant)) x,
    ];
    final i = same.indexWhere((x) => x.variant == v.variant);
    return i < 0 ? v.variant : '音色 ${i + 1}';
  }

  /// Languages that have at least one voice, by display name.
  List<String> languages() {
    final set = {for (final v in all) v.language};
    return set.toList()
      ..sort((a, b) => languageName(a).compareTo(languageName(b)));
  }
}

/// A natural voice's name in lists: "Kristin · natural", "Lessac · natural
/// HD", "Alpha · Kokoro". The quality is said: one speaker can be on the
/// phone at two.
String naturalName(NeuralVoice v) {
  final pack = v.pack;
  if (pack != null) return '${v.name} · ${pack.name}';
  return switch (v.quality) {
    'high' => '${v.name} · 自然 HD',
    'low' || 'x_low' => '${v.name} · 自然（低）',
    _ => '${v.name} · 自然',
  };
}

String languageName(String code) => _languages[code] ?? code.toUpperCase();

String regionLabel(String code) => _regions[code] ?? code;

const _languages = {
  'af': '南非荷兰语', 'am': '阿姆哈拉语', 'ar': '阿拉伯语', 'as': '阿萨姆语', 'be': '白俄罗斯语',
  'bg': '保加利亚语', 'bn': '孟加拉语', 'bs': '波斯尼亚语', 'ca': '加泰罗尼亚语', 'cs': '捷克语',
  'cy': '威尔士语', 'da': '丹麦语', 'de': '德语', 'el': '希腊语', 'en': '英语',
  'es': '西班牙语', 'et': '爱沙尼亚语', 'eu': '巴斯克语', 'fa': '波斯语', 'fi': '芬兰语',
  'fil': '菲律宾语', 'fr': '法语', 'ga': '爱尔兰语', 'gl': '加利西亚语', 'gu': '古吉拉特语',
  'he': '希伯来语', 'hi': '印地语', 'hr': '克罗地亚语', 'hu': '匈牙利语', 'hy': '亚美尼亚语',
  'id': '印度尼西亚语', 'is': '冰岛语', 'it': '意大利语', 'ja': '日语', 'jv': '爪哇语',
  'ka': '格鲁吉亚语', 'kk': '哈萨克语', 'km': '高棉语', 'kn': '卡纳达语', 'ko': '韩语',
  'la': '拉丁语', 'lo': '老挝语', 'lt': '立陶宛语', 'lv': '拉脱维亚语', 'mk': '马其顿语',
  'ml': '马拉雅拉姆语', 'mn': '蒙古语', 'mr': '马拉地语', 'ms': '马来语', 'my': '缅甸语',
  'nb': '挪威语', 'ne': '尼泊尔语', 'nl': '荷兰语', 'no': '挪威语', 'or': '奥里亚语',
  'pa': '旁遮普语', 'pl': '波兰语', 'pt': '葡萄牙语', 'ro': '罗马尼亚语', 'ru': '俄语',
  'si': '僧伽罗语', 'sk': '斯洛伐克语', 'sl': '斯洛文尼亚语', 'sq': '阿尔巴尼亚语', 'sr': '塞尔维亚语',
  'su': '巽他语', 'sv': '瑞典语', 'sw': '斯瓦希里语', 'ta': '泰米尔语', 'te': '泰卢固语',
  'th': '泰语', 'tl': '菲律宾语', 'tr': '土耳其语', 'uk': '乌克兰语', 'ur': '乌尔都语',
  'uz': '乌兹别克语', 'vi': '越南语', 'yue': '粤语', 'zh': '中文', 'zu': '祖鲁语',
  'brx': '博多语', 'doi': '多格拉语', 'kok': '孔卡尼语', 'mai': '迈蒂利语', 'mni': '曼尼普尔语',
  'sat': '桑塔利语', 'sd': '信德语', 'ks': '克什米尔语', 'sa': '梵语', 'ps': '普什图语',
  'so': '索马里语', 'ha': '豪萨语', 'yo': '约鲁巴语', 'ig': '伊博语', 'mt': '马耳他语',
  'lb': '卢森堡语', 'gd': '苏格兰盖尔语', 'fy': '弗里西语', 'bo': '藏语', 'ug': '维吾尔语',
  'ku': '库尔德语',
};

const _regions = {
  'US': '美国', 'GB': '英国', 'AU': '澳大利亚', 'IN': '印度', 'CA': '加拿大',
  'IE': '爱尔兰', 'NZ': '新西兰', 'ZA': '南非', 'NG': '尼日利亚', 'BD': '孟加拉国',
  'ES': '西班牙', 'MX': '墨西哥', 'FR': '法国', 'DE': '德国', 'BR': '巴西',
  'PT': '葡萄牙', 'CN': '中国', 'TW': '台湾', 'HK': '香港', 'JP': '日本',
  'KR': '韩国', 'RU': '俄罗斯', 'IT': '意大利', 'NL': '荷兰', 'BE': '比利时',
  'CH': '瑞士', 'AT': '奥地利', 'SG': '新加坡', 'PH': '菲律宾', 'PK': '巴基斯坦',
  'NP': '尼泊尔', 'LK': '斯里兰卡', 'EG': '埃及', 'SA': '沙特阿拉伯', 'AE': '阿联酋',
  'AR': '阿根廷', 'JO': '约旦', 'CZ': '捷克', 'DK': '丹麦', 'GR': '希腊',
  'IR': '伊朗', 'FI': '芬兰', 'HU': '匈牙利', 'IS': '冰岛', 'GE': '格鲁吉亚',
  'KZ': '哈萨克斯坦', 'TR': '土耳其', 'LU': '卢森堡', 'LV': '拉脱维亚', 'NO': '挪威',
  'PL': '波兰', 'RO': '罗马尼亚', 'SK': '斯洛伐克', 'SI': '斯洛文尼亚', 'AL': '阿尔巴尼亚',
  'RS': '塞尔维亚', 'SE': '瑞典', 'CD': '刚果（金）', 'UA': '乌克兰', 'VN': '越南',
  'ID': '印度尼西亚',
};
