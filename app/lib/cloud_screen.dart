import 'dart:async';

import 'package:flutter/material.dart';

import 'cloud_voices.dart';
import 'speech_service.dart';
import 'theme.dart';
import 'ui.dart';

/// Cloud voices on the reader's own key: OpenAI, Google Cloud or Microsoft
/// Azure. One service at a time: its key, what it costs, and its voices in
/// the book's language.
class CloudVoicesScreen extends StatefulWidget {
  const CloudVoicesScreen({super.key, this.selected, this.onChoose, this.language = 'en', this.service});

  /// The voice in use, to mark.
  final String? selected;

  /// Use this voice ("cloud:<service>:<id>"); null shows the lists only.
  final ValueChanged<String>? onChoose;

  /// The book's language ("en"): the voices shown first.
  final String language;

  /// The service to open on (else the one in use, or the first with a key).
  final CloudService? service;

  @override
  State<CloudVoicesScreen> createState() => _CloudVoicesScreenState();
}

class _CloudVoicesScreenState extends State<CloudVoicesScreen> {
  final _cloud = CloudVoices.instance;
  final _key = TextEditingController();
  final _region = TextEditingController();
  late final _style = TextEditingController(text: _cloud.openAiStyle);
  late CloudService _service = widget.service ??
      _cloud.byVoiceName(widget.selected)?.service ??
      CloudService.values.where(_cloud.hasKey).firstOrNull ??
      CloudService.openai;
  bool _busy = false;
  bool _allLanguages = false;
  String? _problem;
  String _query = '';
  ({int sentences, int bytes})? _kept;

  @override
  void initState() {
    super.initState();
    _cloud.addListener(_refresh);
    unawaited(_loadKept());
  }

  @override
  void dispose() {
    _cloud.removeListener(_refresh);
    _key.dispose();
    _region.dispose();
    _style.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _loadKept() async {
    final k = await _cloud.kept();
    if (mounted) setState(() => _kept = k);
  }

  static const _sites = {
    CloudService.openai: 'https://platform.openai.com/api-keys',
    CloudService.google: 'https://console.cloud.google.com/apis/credentials',
    CloudService.azure: 'https://portal.azure.com/#create/Microsoft.CognitiveServicesSpeechServices',
  };

  static const _how = {
    CloudService.openai: '在 platform.openai.com 的“API keys”里点“Create new secret key”。'
        'OpenAI 会向密钥所属账号收费，所以账号里需要有付款方式或余额。',
    CloudService.google: '在 Google Cloud 控制台里为项目开启 Cloud Text-to-Speech API，'
        '再到“凭据 → 创建凭据 → API 密钥”（最好限制为该 API）。每月前一百万字符起免费。',
    CloudService.azure: '在 portal.azure.com 创建一个“语音”资源（免费的 F0 档每月 50 万字符），'
        '再到“密钥和终结点”复制“密钥 1”和区域，例如“westeurope”。',
  };

  static const _price = {
    CloudService.openai: '一百万字符约 15 美元（一部长篇小说），TTS-1 HD 约 30 美元。',
    CloudService.google: '标准音色一百万字符约 4 美元，Neural2 和 WaveNet 约 16 美元，Chirp HD 约 30 美元；'
        '每月还有免费额度。',
    CloudService.azure: '一百万字符约 15 美元；免费档每月可覆盖 50 万字符。',
  };

  Future<void> _saveKey() async {
    final key = _key.text.trim();
    if (key.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await _cloud.setKey(_service, key, region: _region.text);
      _key.clear();
    } on CloudError catch (e) {
      if (mounted) setState(() => _problem = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _forgetKey() async {
    final s = _service;
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove the ${s.label} key?'),
        content: const Text('它的音色会从音色列表中消失，用它的音色朗读的书会改用手机自带的音色。'
            '已保存在手机上的句子会保留，直到你清除它们。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('保留')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('移除')),
        ],
      ),
    );
    if (sure == true) await _cloud.setKey(s, null);
  }

  Future<void> _refreshVoices() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await _cloud.refreshVoices(_service);
    } on CloudError catch (e) {
      if (mounted) setState(() => _problem = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _speaks(CloudVoice v) {
    if (v.language.isEmpty) return true;
    final l = v.language.toLowerCase();
    return l == widget.language.toLowerCase() || l.startsWith('${widget.language.toLowerCase()}-') || v.id.contains('Multilingual');
  }

  @override
  Widget build(BuildContext context) {
    final soft = Skin.ui(size: 14, weight: FontWeight.w400, color: Skin.inkSoftOn(context)).copyWith(height: 1.45);
    final faint = Skin.ui(size: 13, weight: FontWeight.w400, color: Skin.inkFaintOn(context)).copyWith(height: 1.4);
    final s = _service;
    final has = _cloud.hasKey(s);
    final q = _query.trim().toLowerCase();
    final all = _cloud.voicesOf(s);
    final ours = s == CloudService.openai || _allLanguages ? all : all.where(_speaks).toList();
    final voices = [
      for (final v in ours)
        if (q.isEmpty || '${v.name} ${v.note} ${v.language} ${v.id}'.toLowerCase().contains(q)) v,
    ];
    return Scaffold(
      body: DecoratedBox(
        decoration: Skin.groundDecoration(context),
        child: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ScreenTopBar(title: '云端语音', onBack: () => Navigator.of(context).maybePop()),
              Expanded(
                child: ListView(
                  padding: EdgeInsets.fromLTRB(Gap.page, 0, Gap.page, Gap.xxl + MediaQuery.viewPaddingOf(context).bottom),
                  children: [
                    Text(
                      '用你自己的密钥通过 OpenAI、Google 或 Microsoft 语音朗读，费用由你在这些平台的账号支付，'
                      '只有 ElevenLabs 价格的十分之一甚至更少。读给我看 没有自己的账号：'
                      '要读的句子从你的手机直接发往对应服务，不会发到别处。每句只合成一次并保存在手机上，'
                      '再听、以任何速度听都不再花钱。',
                      style: soft,
                    ),
                    const SizedBox(height: Gap.l),
                    ChoiceRow<CloudService>(
                      options: [for (final c in CloudService.values) (c, c == CloudService.azure ? 'Azure' : c == CloudService.google ? 'Google' : c.label)],
                      value: s,
                      onChanged: (c) => setState(() {
                        _service = c;
                        _problem = null;
                        _query = '';
                      }),
                    ),
                    const SizedBox(height: Gap.s),
                    Text(_price[s]!, style: faint),
                    const SizedBox(height: Gap.l),
                    SectionTitle('Your ${s.label} key'),
                    if (has)
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Key ${_cloud.keyHint(s)} is set${s == CloudService.azure ? ' · ${_cloud.azureRegion}' : ''}',
                              style: Skin.label(context, size: 15),
                            ),
                          ),
                          TextButton(onPressed: _forgetKey, child: const Text('移除')),
                        ],
                      )
                    else ...[
                      TextField(
                        controller: _key,
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        decoration: InputDecoration(hintText: 'Paste your ${s.label} API key'),
                        onSubmitted: (_) => unawaited(_saveKey()),
                      ),
                      if (s == CloudService.azure) ...[
                        const SizedBox(height: Gap.s),
                        TextField(
                          controller: _region,
                          autocorrect: false,
                          enableSuggestions: false,
                          decoration: const InputDecoration(hintText: '区域，如 westeurope 或 eastus'),
                        ),
                      ],
                      const SizedBox(height: Gap.s),
                      Text(_how[s]!, style: faint),
                      const SizedBox(height: Gap.s),
                      Row(
                        children: [
                          TextButton(
                            onPressed: () => unawaited(const SpeechService().openUrl(_sites[s]!)),
                            child: Text('Open ${s == CloudService.openai ? 'OpenAI' : s == CloudService.google ? 'Google Cloud' : 'Azure'}'),
                          ),
                          const Spacer(),
                          FilledButton(
                            onPressed: _busy ? null : () => unawaited(_saveKey()),
                            child: Text(_busy ? 'Checking…' : '保存'),
                          ),
                        ],
                      ),
                    ],
                    if (_problem != null) ...[
                      const SizedBox(height: Gap.s),
                      Text(_problem!, style: faint.copyWith(color: Skin.dangerOn(context))),
                    ],
                    if (has && s == CloudService.openai) ..._openAi(context, faint),
                    if (has) ...[
                      const SizedBox(height: Gap.xl),
                      Row(
                        children: [
                          const Expanded(child: SectionTitle('Voices')),
                          if (s != CloudService.openai)
                            TextButton.icon(
                              onPressed: _busy ? null : () => unawaited(_refreshVoices()),
                              icon: const Icon(Icons.refresh_rounded, size: 18),
                              label: const Text('刷新'),
                            ),
                        ],
                      ),
                      if (s != CloudService.openai) ...[
                        SwitchRow(
                          title: '所有语言',
                          subtitle: _allLanguages
                              ? 'All ${all.length} voices'
                              : '${all.where(_speaks).length} that speak this book\'s language',
                          value: _allLanguages,
                          padding: EdgeInsets.zero,
                          onChanged: (v) => setState(() => _allLanguages = v),
                        ),
                        const SizedBox(height: Gap.s),
                      ],
                      if (ours.length > 8) ...[
                        SearchField(hint: '查找音色', onChanged: (v) => setState(() => _query = v)),
                        const SizedBox(height: Gap.m),
                      ],
                      if (s == CloudService.openai)
                        Padding(
                          padding: const EdgeInsets.only(bottom: Gap.s),
                          child: Text(
                              'OpenAI 的音色能读各种语言，但英文最自然。'
                              '文字高亮是根据语音反推的，比别的音色稍不那么精确。',
                              style: faint),
                        ),
                      if (voices.isEmpty) Text('这里没有语音。', style: faint),
                      for (final v in voices) _voiceRow(context, v),
                    ],
                    if (_kept != null && _kept!.sentences > 0) ...[
                      const SizedBox(height: Gap.xl),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Kept on the phone: ${_kept!.sentences} sentences · ${(_kept!.bytes / 1048576).round()} MB',
                              style: Skin.meta(context),
                            ),
                          ),
                          TextButton(
                            onPressed: () async {
                              await _cloud.clearKept();
                              await _loadKept();
                            },
                            child: const Text('清除'),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _openAi(BuildContext context, TextStyle faint) {
    final m = _cloud.openAiModel;
    return [
      const SizedBox(height: Gap.xl),
      const SectionTitle('Model'),
      ChoiceRow<OpenAiModel>(
        options: [for (final x in OpenAiModel.all) (x, x.label)],
        value: m,
        onChanged: (x) => unawaited(_cloud.setOpenAiModel(x)),
      ),
      const SizedBox(height: Gap.s),
      Text('${m.note}.', style: faint),
      if (m == OpenAiModel.mini) ...[
        const SizedBox(height: Gap.l),
        const SectionTitle('朗读风格'),
        TextField(
          controller: _style,
          minLines: 2,
          maxLines: 5,
          decoration: const InputDecoration(hintText: '语音的朗读方式'),
          onChanged: (v) => unawaited(_cloud.setOpenAiStyle(v)),
        ),
        const SizedBox(height: Gap.s),
        Text('每句都会告知语音。已生成的句子会保留首次读法，直到风格改变。',
            style: faint),
      ],
    ];
  }

  Widget _voiceRow(BuildContext context, CloudVoice v) {
    final chosen = v.voiceName == widget.selected;
    final choose = widget.onChoose;
    final detail = [
      if (v.language.isNotEmpty) v.language,
      if (v.note.isNotEmpty) v.note,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.only(bottom: Gap.s),
      child: Material(
        color: chosen ? Skin.accentOf(context).withValues(alpha: 0.14) : Skin.capsuleOn(context),
        shape: Skin.cardShape(context, Radii.row),
        child: InkWell(
          customBorder: Skin.cardShape(context, Radii.row),
          onTap: choose == null
              ? null
              : () {
                  choose(v.voiceName);
                  Navigator.of(context).maybePop();
                },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
            child: Row(
              children: [
                Icon(chosen ? Icons.check_circle_rounded : Icons.graphic_eq_rounded,
                    size: 20, color: chosen ? Skin.accentInkOf(context) : Skin.inkSoftOn(context)),
                const SizedBox(width: Gap.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(v.name, style: Skin.label(context, size: 15, color: Skin.inkOn(context))),
                      if (detail.isNotEmpty)
                        Text(detail, maxLines: 2, overflow: TextOverflow.ellipsis, style: Skin.meta(context, size: 10.5)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
