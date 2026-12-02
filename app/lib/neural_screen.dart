import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';

import 'neural_voices.dart';
import 'prefs.dart';
import 'speech_service.dart';
import 'store_build.dart';
import 'theme.dart';
import 'ui.dart';
import 'voices.dart';

/// Natural voices, by language, the book's own first: what each costs, what
/// its recordings may be used for, a sample to hear, what is on the phone,
/// and whether this phone keeps up with each (a measured test, not a guess).
class NeuralVoicesScreen extends StatefulWidget {
  const NeuralVoicesScreen({super.key, this.language});

  /// The language shown first: the book's, when opened from a book; the
  /// phone's otherwise.
  final String? language;

  @override
  State<NeuralVoicesScreen> createState() => _NeuralVoicesScreenState();
}

class _NeuralVoicesScreenState extends State<NeuralVoicesScreen> {
  final _voices = NeuralVoices.instance;

  /// The model being tested ([NeuralVoice.modelId]): the service's, so a
  /// test after a download runs on when this screen is left.
  String? get _testing => _voices.testing;

  /// The voice whose sample is playing.
  String? _hearing;
  StreamSubscription<Map<String, Object?>>? _events;

  /// Other languages opened to show their voices.
  final _open = <String>{};

  /// What the search field holds: voices matching every word of it are
  /// listed instead of the languages.
  String _query = '';

  String get _language =>
      (widget.language ?? PlatformDispatcher.instance.locale.languageCode).toLowerCase();

  @override
  void initState() {
    super.initState();
    _voices.addListener(_changed);
    unawaited(_voices.ready);
    _events = SpeechService.events.listen((e) {
      final type = e['type'];
      if (type != 'urlSampleDone' && type != 'urlSampleFailed') return;
      if (!mounted) return;
      // Only the sample now playing: an older one's late news is ignored.
      if (e['url'] != neuralVoiceFor('$neuralPrefix$_hearing')?.sampleUrl) return;
      setState(() => _hearing = null);
      if (type == 'urlSampleFailed') {
        showSnack(context, '试听没能播放。请检查网络连接。');
      }
    });
  }

  @override
  void dispose() {
    _voices.removeListener(_changed);
    unawaited(_events?.cancel());
    if (_hearing != null) unawaited(const SpeechService().stopUrl());
    super.dispose();
  }

  /// Hear [v] before downloading it, or stop.
  Future<void> _hear(NeuralVoice v) async {
    const svc = SpeechService();
    if (_hearing == v.id) {
      setState(() => _hearing = null);
      await svc.stopUrl();
      return;
    }
    setState(() => _hearing = v.id);
    try {
      await svc.playUrl(v.sampleUrl);
    } on Object {
      if (!mounted) return;
      setState(() => _hearing = null);
      showSnack(context, '试听没能播放。请检查网络连接。');
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  ListeningPrefs get _prefs => ListeningPrefs.loaded ?? ListeningPrefs.memory;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Asked once, before anything is offered.
    if (_prefs.naturalVoices == null && !_asked) {
      _asked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _askFirst());
    }
  }

  bool _asked = false;

  /// What natural voices cost, before any is downloaded; "No thanks" keeps
  /// the phone's voices and the app stops offering these.
  Future<void> _askFirst() async {
    final answer = await _costsAnswer(context, title: '下载语音之前');
    if (!mounted) return;
    // Back only closes the notice and the screen: nothing is decided, so
    // it is asked again next time and the voices row stays.
    if (answer == null) {
      Navigator.of(context).maybePop();
      return;
    }
    final yes = answer;
    setState(() => _prefs.naturalVoices = yes);
    _prefs.save();
    if (!yes) Navigator.of(context).maybePop();
  }

  /// More voices (the Play build): said once what the extra ones' licences
  /// mean, then the catalog is read again with them or without.
  Future<void> _moreVoices(bool on) async {
    if (on) {
      final yes = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('更多语音'),
          content: const Text(
            '这些语音学习的录音，其制作者仅允许非商业用途，或未'
            'say. 读给我看 is free, and listening to your own books with them is personal use. Each '
            "voice's licence stays shown with it: tap it for what its model card says.",
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('稍后')),
            FilledButton(onPressed: () => Navigator.of(context).pop(true), child: const Text('显示它们')),
          ],
        ),
      );
      if (yes != true || !mounted) return;
    }
    setState(() => _prefs.moreVoices = on);
    _prefs.save();
    await _voices.reread(wide: on);
    VoiceCatalog.instance.neuralChanged();
    if (mounted) setState(() {});
  }

  Future<void> _download(NeuralVoice v) async {
    final pack = v.pack;
    final title = pack == null ? 'Download ${v.name}?' : 'Download ${pack.name}?';
    if (!await _costs(context, title: title, size: v.sizeMb, pack: pack)) return;
    if (!mounted) return;
    setState(() => _prefs.naturalVoices = true);
    _prefs.save();
    try {
      await _voices.download(v);
      VoiceCatalog.instance.neuralChanged();
      if (mounted) {
        showSnack(
          context,
          pack == null
              ? '${v.name} is ready. Pick it in a book\'s voices.'
              : '${pack.name} is on the phone. Testing whether this phone keeps up…',
        );
      }
      unawaited(_test(v));
    } on DownloadCancelled {
      if (mounted) showSnack(context, '下载已停止。');
    } on NoSpaceForVoice {
      if (mounted) {
        showSnack(
          context,
          '手机剩余空间不够。这个音色在安装过程中大约需要 '
          '${(spaceForVoice(v.bytes) / (1024 * 1024)).round()} MB 可用空间。'
          '清出一些空间再试：已经下载的内容都会保留。',
          long: true,
        );
      }
    } on Object catch (e) {
      debugPrint('Natural voice ${v.modelId}: download failed: $e');
      if (mounted) {
        showSnack(
          context,
          e is SocketException || e is HttpException || e is TimeoutException
              ? '下载中断了。请检查网络后重试：它会从断开的地方接着下载。'
              : '这个音色在这台手机上装不起来。请重试，或换一个音色。',
          long: true,
        );
      }
    }
  }

  /// Measure [v] on this phone, and keep what it measured. A model that
  /// must keep up (Kokoro) is offered for reading only if it does.
  Future<void> _test(NeuralVoice v) async {
    if (_testing != null) return;
    try {
      final r = await _voices.testSpeed(v);
      if (r == null) return;
      VoiceCatalog.instance.neuralChanged();
      final pack = v.pack;
      if (mounted && pack != null && pack.mustKeepUp) {
        showSnack(
          context,
          NeuralVoices.keepsUp(r)
              ? '${pack.name} keeps up on this phone. Its voices are in a book\'s voices.'
              : '${pack.name} is too slow for this phone, so it is not offered for reading. Remove it to free the space.',
          long: true,
        );
      }
    } on Object catch (e) {
      debugPrint('Natural voice ${v.modelId}: speed test failed: $e');
      if (mounted) showSnack(context, '这个音色在这台手机上不工作。可以移除它，或换个音色。', long: true);
    }
  }

  Future<void> _remove(NeuralVoice v) async {
    final pack = v.pack;
    final names = {
      for (final x in pack == null ? [v] : _voices.catalog?.speakersOf(pack) ?? [v]) x.voiceName,
    };
    await _voices.remove(v);
    _forgetVoices(names);
    VoiceCatalog.instance.neuralChanged();
  }

  Future<void> _removeAll() async {
    final ok = await confirm(
      context,
      title: '移除所有自然语音？',
      body: '所有自然语音都会从手机删除，释放空间。用过它们的书会改用手机自带的音色朗读。'
          '你的书和阅读位置都会保留，任何音色也都可以重新下载。',
      action: '全部移除',
    );
    if (!ok) return;
    final names = {for (final v in _voices.installedVoices) v.voiceName};
    await _voices.removeAll();
    _forgetVoices(names);
    VoiceCatalog.instance.neuralChanged();
    if (mounted) showSnack(context, '自然语音已移除。');
  }

  /// Books and languages set to a removed voice go back to the phone's.
  void _forgetVoices(Set<String> names) {
    final p = _prefs;
    p.voiceByBook.removeWhere((_, v) => names.contains(v));
    p.voiceByLanguage.removeWhere((_, v) => names.contains(v));
    p.dialogueByBook.removeWhere((_, v) => names.contains(v));
    for (final book in [...p.castByBook.keys]) {
      p.setCast(book, p.castByBook[book]!.without(names));
    }
    p.save();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: DecoratedBox(
          decoration: Skin.groundDecoration(context),
          child: SafeArea(
            bottom: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ScreenTopBar(title: '自然语音', onBack: () => Navigator.of(context).maybePop()),
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.fromLTRB(
                        Gap.page, 0, Gap.page, Gap.xxl + MediaQuery.viewPaddingOf(context).bottom),
                    children: [
                      Text(
                        '像真人一样的语音，由你的手机生成，下载完成后就不需要网络。'
                        '它们比手机自带的音色更费电。每次下载后，读给我看 会测试这台手机跟不跟得上。',
                        style: Skin.ui(size: 14, weight: FontWeight.w400, color: Skin.inkSoftOn(context))
                            .copyWith(height: 1.45),
                      ),
                      const SizedBox(height: Gap.l),
                      SwitchRow(
                        title: '提供自然语音',
                        subtitle: _prefs.naturalVoices ?? false
                            ? '开启：它们会出现在音色选择里'
                            : '关闭：只用手机自带的音色，也不提供下载',
                        value: _prefs.naturalVoices ?? false,
                        padding: EdgeInsets.zero,
                        onChanged: (v) {
                          setState(() => _prefs.naturalVoices = v);
                          _prefs.save();
                        },
                      ),
                      if (_voices.installedVoices.isNotEmpty) ...[
                        const SizedBox(height: Gap.s),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                'On this phone: ${_onPhone()} · ${(_voices.bytesUsed / 1048576).round()} MB',
                                style: Skin.meta(context),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: _removeAll,
                              icon: const Icon(Icons.delete_outline_rounded, size: 18),
                              label: const Text('全部移除'),
                            ),
                          ],
                        ),
                      ],
                      const SizedBox(height: Gap.m),
                      if (_prefs.naturalVoices ?? false) ...[
                        SearchField(
                          hint: '搜索：名字、语言，或“british female”',
                          onChanged: (v) => setState(() => _query = v),
                        ),
                        const SizedBox(height: Gap.l),
                        ...(_query.trim().isEmpty ? _offer(context) : _found(context)),
                        // The Play build lists only open voices unless asked.
                        if (playBuild) ...[
                          const SizedBox(height: Gap.l),
                          SwitchRow(
                            title: '更多语音',
                            subtitle: '也列出录音只允许非商业用途的语音，'
                                '以及没有注明许可的语音',
                            value: _prefs.moreVoices,
                            padding: EdgeInsets.zero,
                            onChanged: _moreVoices,
                          ),
                        ],
                      ],
                      const SizedBox(height: Gap.l),
                      Text(
                        'Piper 语音，以及 Kokoro 和 Kitten（一次下载含多个语音）；'
                        '由 sherpa-onnx 合成语音。每个音色都沿用它所学录音的许可，并随它一起显示：'
                        '点一下许可，就能看到它的模型卡说明。',
                        style: Skin.ui(size: 12.5, weight: FontWeight.w400, color: Skin.inkFaintOn(context)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  /// "3 voices", or "31 voices in 3 downloads" when a model holds many.
  String _onPhone() {
    final here = _voices.installedVoices;
    final downloads = {for (final v in here) v.modelId}.length;
    return _count(here.length, 'voice') + (downloads < here.length ? ' in ${_count(downloads, 'download')}' : '');
  }

  /// The voices on offer: the shown language's, those on the phone in
  /// other languages, then every other language, folded.
  List<Widget> _offer(BuildContext context) {
    final catalog = _voices.catalog;
    if (catalog == null) {
      return const [
        Padding(padding: EdgeInsets.all(Gap.xl), child: Center(child: CircularProgressIndicator())),
      ];
    }
    final language = _language;
    final name = languageName(language);
    final own = catalog.forLanguage(language);
    // On the phone in other languages: so they can be tested and removed. A
    // model that also speaks this language is shown with it already.
    final shown = {for (final v in own) v.pack?.id};
    final elsewhere = [
      for (final v in _voices.installedVoices)
        if (v.language != language && !shown.contains(v.pack?.id ?? '')) v,
    ];
    final others = catalog.languages.where((l) => l != language).toList()
      ..sort((a, b) => languageName(a).compareTo(languageName(b)));
    return [
      SectionTitle('$name 的自然语音'),
      const SizedBox(height: Gap.s),
      if (own.isEmpty)
        Text(
          '暂时没有 $name 的自然语音，先用手机自带的音色。',
          style: Skin.ui(size: 14, weight: FontWeight.w500, color: Skin.inkSoftOn(context)).copyWith(height: 1.4),
        )
      else
        ..._languageVoices(context, own),
      if (elsewhere.isNotEmpty) ...[
        const SizedBox(height: Gap.xl),
        const SectionTitle('在这台手机上'),
        const SizedBox(height: Gap.s),
        ..._languageVoices(context, elsewhere, regions: false, speakers: false),
      ],
      const SizedBox(height: Gap.xl),
      SectionTitle('其他语言', note: '${others.length}'),
      const SizedBox(height: Gap.s),
      for (final l in others) ...[
        _LanguageFold(
          name: languageName(l),
          count: catalog.forLanguage(l).length,
          open: _open.contains(l),
          onTap: () => setState(() => _open.contains(l) ? _open.remove(l) : _open.add(l)),
        ),
        if (_open.contains(l)) ..._languageVoices(context, catalog.forLanguage(l)),
      ],
    ];
  }

  /// Every voice that matches the search ([voiceMatches]), whatever its
  /// language.
  List<Widget> _found(BuildContext context) {
    final catalog = _voices.catalog;
    if (catalog == null) return _offer(context);
    final found = [
      for (final l in catalog.languages)
        for (final v in catalog.forLanguage(l))
          if (voiceMatches(v, _query)) v,
    ];
    return [
      SectionTitle('找到', note: '${found.length}'),
      const SizedBox(height: Gap.s),
      if (found.isEmpty)
        Text('没有匹配的音色。试试语言、口音（如“british”）或“female”。',
            style: Skin.ui(size: 14, weight: FontWeight.w500, color: Skin.inkSoftOn(context)).copyWith(height: 1.4))
      else
        ..._languageVoices(context, found, regions: false),
    ];
  }

  /// [voices] as rows: Piper's one by one (under their region, when the
  /// language is spoken in more than one), then each bigger model's card,
  /// with its speakers unless [speakers] is false.
  List<Widget> _languageVoices(BuildContext context, List<NeuralVoice> voices,
      {bool regions = true, bool speakers = true}) {
    // Those on the phone first, then the ones 读给我看 first offered (they
    // have a word said about them), then the rest as the catalog has them.
    final piper = [
      for (final pass in [0, 1, 2])
        for (final v in voices)
          if (v.pack == null && pass == (_voices.installed(v) ? 0 : (v.blurb.isNotEmpty ? 1 : 2))) v,
    ];
    final packs = <NeuralPack, List<NeuralVoice>>{};
    for (final v in voices) {
      if (v.pack case final p?) packs.putIfAbsent(p, () => []).add(v);
    }
    final byRegion = <String, List<NeuralVoice>>{};
    for (final v in piper) {
      byRegion.putIfAbsent(regionLabel(v.region), () => []).add(v);
    }
    return [
      for (final group in byRegion.entries) ...[
        if (regions && byRegion.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.xs, Gap.s, 0, Gap.xs),
            child: Eyebrow(group.key),
          ),
        for (final v in group.value) _row(context, v),
      ],
      for (final e in packs.entries) _packCard(context, e.key, e.value, showSpeakers: speakers),
    ];
  }

  /// What the speed test found, in words; red when it is too slow.
  (String, bool)? _speedNote(double? speed) {
    if (speed == null) return null;
    final x = speed.toStringAsFixed(1);
    if (speed >= 1.6) return ('轻松跟上（$x× 实时）', false);
    if (NeuralVoices.keepsUp(speed)) return ('刚好跟上（$x× 实时）', false);
    return ('这台手机太慢（$x× 实时）', true);
  }

  Widget _row(BuildContext context, NeuralVoice v) {
    final here = _voices.installed(v);
    final progress = _voices.downloading[v.modelId];
    final testing = _testing == v.modelId;
    final speed = _speedNote(here ? _voices.speedOf(v) : null);
    var status = '';
    var slow = false;
    if (progress != null) {
      status = progress >= 0.9 ? '正在解包…' : '正在下载 ${(progress * 100).round()}%';
    } else if (testing) {
      status = '正在这台手机上测试…';
    } else if (speed != null) {
      status = speed.$1;
      slow = speed.$2;
    } else if (here) {
      status = '在手机上';
    }
    final language =
        v.region.isEmpty ? languageName(v.language) : '${languageName(v.language)} (${regionLabel(v.region)})';
    final facts = [language, _quality(v.quality), '${v.sizeMb} MB', if (v.blurb.isNotEmpty) v.blurb];
    return _Capsule(
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${v.name}${v.hd ? '  ·  HD' : ''}', style: Skin.title(context, size: 18)),
                Text(facts.join(' · ').toUpperCase(), style: Skin.meta(context, size: 10)),
                const SizedBox(height: 2),
                _LicenceLine(licence: v.licence, onTap: () => _showLicence(context, v.name, v.licence)),
                if (status.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(status,
                      style: Skin.ui(
                          size: 13,
                          weight: FontWeight.w600,
                          color: slow ? Skin.dangerOn(context) : Skin.accentInkOf(context))),
                ],
                if (progress != null) ...[
                  const SizedBox(height: 6),
                  LinearProgressIndicator(value: progress >= 0.9 ? null : progress / 0.9),
                ],
              ],
            ),
          ),
          ..._actions(context, v, here: here, progress: progress, testing: testing),
        ],
      ),
    );
  }

  /// Stop a download; or the voice's menu once it is here; or a sample and
  /// a download before.
  List<Widget> _actions(BuildContext context, NeuralVoice v,
      {required bool here, required double? progress, required bool testing, String? label}) {
    final name = label ?? v.name;
    if (progress != null) {
      return [
        if (progress < 0.9)
          IconButton(
            tooltip: '停止下载 $name',
            icon: Icon(Icons.close_rounded, color: Skin.inkSoftOn(context)),
            onPressed: () => _voices.cancel(v),
          ),
      ];
    }
    if (testing) return const [];
    if (here) {
      return [
        PopupMenuButton<String>(
          tooltip: '更多',
          onSelected: (a) => switch (a) {
            'test' => _test(v),
            'licence' => _showLicence(context, name, v.pack?.licence ?? v.licence),
            _ => _remove(v),
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'test', child: Text('测试速度')),
            PopupMenuItem(value: 'licence', child: Text('许可')),
            PopupMenuItem(value: 'remove', child: Text('移除')),
          ],
        ),
      ];
    }
    return [
      if (v.pack == null) _hearButton(context, v),
      IconButton(
        tooltip: 'Download $name',
        icon: Icon(Icons.download_rounded, color: Skin.accentInkOf(context)),
        onPressed: () => _download(v),
      ),
    ];
  }

  Widget _hearButton(BuildContext context, NeuralVoice v) => IconButton(
        tooltip: _hearing == v.id
            ? 'Stop'
            : v.sampleUrl.isEmpty
                ? 'No sample of ${v.name}'
                : 'Hear ${v.name}',
        icon: Icon(
          _hearing == v.id ? Icons.stop_rounded : Icons.play_arrow_rounded,
          color: Skin.inkSoftOn(context),
        ),
        onPressed: v.sampleUrl.isEmpty ? null : () => _hear(v),
      );

  /// A model with many speakers (Kokoro, Kitten): one download, tested as
  /// one, and its [speakers] in this language, each with a sample (unless
  /// [showSpeakers] is false).
  Widget _packCard(BuildContext context, NeuralPack pack, List<NeuralVoice> speakers, {bool showSpeakers = true}) {
    final first = speakers.first;
    final here = _voices.installed(first);
    final progress = _voices.downloading[pack.id];
    final testing = _testing == pack.id;
    final fits = _voices.fits(pack);
    final measured = here ? _voices.speedOf(first) : null;
    final speed = _speedNote(measured);
    final all = _voices.catalog?.speakersOf(pack) ?? speakers;
    final languages = {for (final v in all) v.language};
    var status = '';
    var slow = false;
    if (!fits && !here) {
      final memory = NeuralEngine.instance.memoryMb;
      status = '需要 ${_gb(pack.minMemoryMb)} GB 以上内存的手机'
          '${memory == null ? '。' : '；这台有 ${_gb(memory)} GB。'}';
      slow = true;
    } else if (progress != null) {
      status = progress >= 0.9 ? '正在解包…这要等一会儿' : '正在下载 ${(progress * 100).round()}%';
    } else if (testing) {
      status = '正在这台手机上测试…';
    } else if (speed != null) {
      status = speed.$1;
      slow = speed.$2;
      if (slow && pack.mustKeepUp) status += '：不提供用于朗读';
    } else if (here) {
      status = pack.mustKeepUp ? '还没测试：测一下才能用它朗读' : '在手机上';
    } else {
      status = pack.mustKeepUp ? '下载后才测试；跟得上才提供使用' : '';
    }
    final spoken = {for (final v in speakers) v.language};
    final count = spoken.length == 1
        ? _count(speakers.length, '${languageName(first.language)} voice') +
            (languages.length > 1 ? ' · ${all.length} in ${languages.length} languages' : '')
        : '${_count(all.length, 'voice')} in ${languages.length} languages';
    return _Capsule(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(pack.name, style: Skin.title(context, size: 18)),
                    Text('${pack.sizeMb} MB · $count'.toUpperCase(), style: Skin.meta(context, size: 10)),
                  ],
                ),
              ),
              if (fits || here)
                ..._actions(context, first, here: here, progress: progress, testing: testing, label: pack.name),
            ],
          ),
          const SizedBox(height: 4),
          Text(pack.blurb,
              style: Skin.ui(size: 13.5, weight: FontWeight.w400, color: Skin.inkSoftOn(context)).copyWith(height: 1.35)),
          const SizedBox(height: 2),
          _LicenceLine(licence: pack.licence, onTap: () => _showLicence(context, pack.name, pack.licence)),
          if (status.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(status,
                style: Skin.ui(
                    size: 13, weight: FontWeight.w600, color: slow ? Skin.dangerOn(context) : Skin.accentInkOf(context))),
          ],
          if (progress != null) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(value: progress >= 0.9 ? null : progress / 0.9),
          ],
          if (here && measured == null && !testing && fits && progress == null) ...[
            const SizedBox(height: Gap.xs),
            TextButton.icon(
              onPressed: () => _test(first),
              icon: const Icon(Icons.speed_rounded, size: 18),
              label: const Text('测试速度'),
            ),
          ],
          if (showSpeakers) ...[
            const SizedBox(height: Gap.xs),
            for (final v in speakers) _speakerRow(context, v),
          ],
        ],
      ),
    );
  }

  /// One speaker of a bigger model: its name, what its makers say of it,
  /// and its sample.
  Widget _speakerRow(BuildContext context, NeuralVoice v) {
    final facts = [
      if (v.region.isNotEmpty) regionLabel(v.region),
      if (v.gender.isNotEmpty) v.gender,
      if (v.grade.isNotEmpty) 'grade ${v.grade}',
    ].join(' · ');
    return Row(
      children: [
        Expanded(
          child: Text.rich(
            TextSpan(children: [
              TextSpan(text: v.name, style: Skin.ui(size: 15, weight: FontWeight.w600, color: Skin.inkOn(context))),
              if (facts.isNotEmpty)
                TextSpan(
                  text: '   ${facts.toUpperCase()}',
                  style: Skin.meta(context, size: 10),
                ),
            ]),
          ),
        ),
        _hearButton(context, v),
      ],
    );
  }
}

/// "1 voice", "3 voices".
String _count(int n, String what) => '$n ${n == 1 ? what : '${what}s'}';

/// Megabytes as the gigabytes a phone is sold with: 5,600 MB is a 6 GB phone.
int _gb(int mb) => (mb + 1023) ~/ 1024;

String _quality(String q) => switch (q) {
      'x_low' || 'low' => 'low',
      'high' => 'high',
      _ => 'medium',
    };

/// A voice row's ground.
class _Capsule extends StatelessWidget {
  const _Capsule({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: Gap.s),
        child: Container(
          padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.s, Gap.m),
          decoration: BoxDecoration(
            color: Skin.capsuleOn(context),
            borderRadius: BorderRadius.circular(Radii.card / 1.5),
          ),
          child: child,
        ),
      );
}

/// A voice's licence, in a word or two, coloured by what it allows; tap for
/// the whole of it.
class _LicenceLine extends StatelessWidget {
  const _LicenceLine({required this.licence, required this.onTap});

  final VoiceLicence licence;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = switch (licence.use) {
      LicenceUse.free || LicenceUse.credit => Skin.inkSoftOn(context),
      LicenceUse.noncommercial => Skin.cautionOn(context),
      LicenceUse.restricted || LicenceUse.unclear => Skin.dangerOn(context),
    };
    return Semantics(
      button: true,
      label: 'Licence: ${licence.name}, ${licence.summary}',
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Radii.pill),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          // Whole, over two lines if need be: "No licence granted" cut short
          // to "No licence grant…" said too little.
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(Icons.gavel_rounded, size: 13, color: color),
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  '${licence.name} · ${licence.summary}',
                  style: Skin.ui(size: 12.5, weight: FontWeight.w600, color: color),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Another language's heading: tap to show its voices, or fold them away.
class _LanguageFold extends StatelessWidget {
  const _LanguageFold({required this.name, required this.count, required this.open, required this.onTap});

  final String name;
  final int count;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(Radii.row),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Text(name, style: Skin.ui(size: 16, weight: FontWeight.w600, color: Skin.inkOn(context))),
              ),
              Text(_count(count, 'voice').toUpperCase(), style: Skin.meta(context)),
              const SizedBox(width: Gap.s),
              AnimatedRotation(
                turns: open ? 0.5 : 0,
                duration: Motion.of(context, Motion.standard),
                child: Icon(Icons.expand_more_rounded, color: Skin.inkFaintOn(context)),
              ),
            ],
          ),
        ),
      );
}

/// A licence in full: what it allows, what to know, and what the model card
/// says, with the way to the card itself.
Future<void> _showLicence(BuildContext context, String voice, VoiceLicence licence) => showDialog<void>(
      context: context,
      builder: (ctx) {
        final body = Skin.ui(size: 14, weight: FontWeight.w400, color: Skin.inkSoftOn(ctx)).copyWith(height: 1.4);
        return AlertDialog(
          title: Text(voice),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${licence.name} · ${licence.summary}',
                    style: Skin.ui(size: 15, weight: FontWeight.w700, color: Skin.inkOn(ctx))),
                if (licence.note.isNotEmpty) ...[
                  const SizedBox(height: Gap.s),
                  Text(licence.note, style: body),
                ],
                if (licence.stated.isNotEmpty) ...[
                  const SizedBox(height: Gap.m),
                  Text('The model card says: ${licence.stated}', style: body),
                ],
                if (licence.dataset.isNotEmpty) ...[
                  const SizedBox(height: Gap.s),
                  SelectableText('Recordings: ${licence.dataset}', style: body),
                ],
              ],
            ),
          ),
          actions: [
            if (licence.card.isNotEmpty)
              TextButton(
                onPressed: () => unawaited(const SpeechService().openUrl(licence.card)),
                child: const Text('模型卡片'),
              ),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
          ],
        );
      },
    );

/// What a natural voice costs: true to go ahead. [pack]: a model with many
/// speakers, whose own costs are said.
Future<bool> _costs(BuildContext context, {required String title, int? size, NeuralPack? pack}) async =>
    await _costsAnswer(context, title: title, size: size, pack: pack) == true;

/// The same notice, null when it was closed with Back or a tap outside
/// (neither yes nor no).
Future<bool?> _costsAnswer(BuildContext context, {required String title, int? size, NeuralPack? pack}) =>
    showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '自然语音听起来像真人，但由你的手机处理：',
                style: Skin.ui(size: 14.5, weight: FontWeight.w500, color: Skin.inkOn(ctx)),
              ),
              const SizedBox(height: Gap.m),
              for (final line in [
                size == null
                    ? '每个音色下载 25 到 125 MB，Kokoro 更大'
                    : '下载 $size MB，保存在手机上',
                if (pack != null && pack.mustKeepUp)
                  '解包时约需 1 GB 可用空间，要花几分钟',
                '朗读时比手机自带音色更费电',
                if (pack != null && pack.mustKeepUp)
                  '朗读时约占用 850 MB 内存'
                else
                  '朗读时最多占用几百 MB 内存',
                if (pack != null && pack.mustKeepUp)
                  '很多手机跟不上它。读给我看 会在下载后测试，'
                      '只有这台手机跟得上时才提供用于朗读'
                else
                  '在较旧或较慢的手机上，语音可能跟不上，句子之间会出现停顿',
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: Gap.s),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('·  ', style: Skin.ui(size: 14, weight: FontWeight.w700, color: Skin.accentInkOf(ctx))),
                      Expanded(
                        child: Text(line,
                            style: Skin.ui(size: 14, weight: FontWeight.w400, color: Skin.inkSoftOn(ctx))
                                .copyWith(height: 1.4)),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: Gap.s),
              Text(
                '除非你选择，否则不会有任何改变。之后也可以随时在'
                '设置 → 收听 → 自然语音 里调整。',
                style: Skin.ui(size: 13, weight: FontWeight.w400, color: Skin.inkFaintOn(ctx)),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('不用了，继续用手机自带的音色'),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(size == null ? '看看有哪些' : '下载')),
        ],
      ),
    );

/// Whether [v] is what [query] asks for: every word of it found in the
/// voice's name, its language, its accent (said as "british" or as "United
/// Kingdom"), whether it is a woman's or a man's voice, its quality or what
/// is said of it.
bool voiceMatches(NeuralVoice v, String query) {
  final words = query.toLowerCase().split(RegExp(r'[\s,]+')).where((w) => w.isNotEmpty);
  final region = v.region.toUpperCase();
  final about = [
    v.name,
    v.id,
    v.language,
    languageName(v.language),
    if (region.isNotEmpty) ...[region, regionLabel(region), ...?_accents[region]],
    v.gender,
    if (v.gender == 'female') 'woman',
    if (v.gender == 'male') 'man',
    v.quality,
    v.blurb,
    v.pack?.name ?? '',
  ].join(' ').toLowerCase();
  // "male" is in "female": a gender is matched as a whole word.
  final whole = RegExp(r'[a-z]+').allMatches(about).map((m) => m[0]!).toSet();
  return words.every((w) => w == 'male' || w == 'man' ? whole.contains(w) : about.contains(w));
}

/// How people name an accent, where its country's name does not say it.
const _accents = {
  'GB': ['british', 'english', 'united kingdom', 'england', 'scottish', 'welsh'],
  'US': ['american', 'usa', 'united states'],
  'IN': ['indian'],
  'AU': ['australian'],
  'IE': ['irish'],
  'CA': ['canadian'],
  'NZ': ['kiwi'],
  'ZA': ['south african'],
  'MX': ['mexican'],
  'ES': ['spain', 'castilian'],
  'BR': ['brazilian'],
  'PT': ['portugal', 'european'],
  'FR': ['france'],
  'BE': ['belgian'],
  'CH': ['swiss'],
  'DE': ['germany'],
  'AT': ['austrian'],
};
