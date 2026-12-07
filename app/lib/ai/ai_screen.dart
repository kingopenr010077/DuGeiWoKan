import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../guide.dart';
import '../prefs.dart';
import '../theme.dart';
import '../ui.dart';
import 'ai_client.dart';
import '../library_store.dart' show LibraryEntry;
import 'memory/memory_background.dart';
import 'memory/memory_builder.dart' show BuildPhase;
import 'memory/memory_service.dart';
import 'ai_consent.dart';
import 'ai_data.dart';
import 'ai_keys.dart';

/// AI chat > settings: the reader's keys, what each job uses, and how they have
/// been used. The memories and their settings join it as they are built.
class AiScreen extends StatefulWidget {
  const AiScreen({super.key, this.ring, this.client});

  final AiRing? ring;
  final AiClient? client;

  @override
  State<AiScreen> createState() => _AiScreenState();
}

class _AiScreenState extends State<AiScreen> {
  AiRing get _ring => widget.ring ?? AiRing.instance;

  @override
  void initState() {
    super.initState();
    _ring.addListener(_changed);
    // The guide to the AI, by itself the first time this page opens.
    final prefs = ListeningPrefs.loaded;
    if (GuideScreen.onFirstLaunch && prefs != null && !prefs.aiGuideShown) {
      prefs.aiGuideShown = true;
      prefs.save();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(showAiGuide(context));
      });
    } else if (_ring.hasKeys && !_ring.consented) {
      // Keys added before this was asked: asked once now.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(ensureAiConsent(context, ring: _ring));
      });
    }
  }

  @override
  void dispose() {
    _ring.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _edit([AiKey? key]) async {
    if (!await ensureAiConsent(context, ring: _ring) || !mounted) return;
    await showModalBottomSheet<void>(
        context: context,
        sheetAnimationStyle: sheetMotion(context),
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => KeySheet(ring: _ring, key: ValueKey(key?.id), editing: key, client: widget.client),
      );
  }

  @override
  Widget build(BuildContext context) {
    final keys = _ring.keys;
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    return Scaffold(
      body: DecoratedBox(
        decoration: Skin.groundDecoration(context),
        child: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ScreenTopBar(title: 'AI 设置', onBack: () => Navigator.of(context).maybePop()),
              Expanded(
                child: ListView(
                  padding: EdgeInsets.fromLTRB(0, 0, 0, Gap.xxl + bottom),
                  children: [
                    _para(
                      context,
                      keys.isEmpty
                          ? '读给我看 用你自己的密钥直接在这台手机上连服务商：没有 读给我看 的服务器。'
                              '在你添加密钥之前，书里的内容不会被发送。'
                          : '你的密钥由这台手机直接发往各服务商。一个密钥用满额度就会休息。'
                              '构建记忆默认只用第一个密钥，除非你让下一个接手。',
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: Gap.page - Gap.s),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: () => unawaited(showAiGuide(context)),
                          icon: const Icon(Icons.school_outlined, size: 18),
                          label: const Text('AI 的工作原理'),
                        ),
                      ),
                    ),
                    const SizedBox(height: Gap.s),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: Gap.page),
                      child: SectionTitle('密钥'),
                    ),
                    const SizedBox(height: Gap.s),
                    for (final k in keys) _KeyRow(ring: _ring, aiKey: k, onTap: () => unawaited(_edit(k))),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(Gap.page, Gap.s, Gap.page, 0),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FilledButton.icon(
                          onPressed: () => unawaited(_edit()),
                          icon: const Icon(Icons.add_rounded),
                          label: Text(keys.isEmpty ? '添加密钥' : '再添加一个密钥'),
                        ),
                      ),
                    ),
                    if (keys.isNotEmpty)
                      for (final job in AiJob.values) ...[
                        const SizedBox(height: Gap.xl),
                        _JobOrder(ring: _ring, job: job),
                      ],
                    if (keys.isNotEmpty) ...[
                      const SizedBox(height: Gap.xl),
                      const _Memories(),
                      const SizedBox(height: Gap.xl),
                      const _TalkSettings(),
                    ],
                    const SizedBox(height: Gap.xl),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: Gap.page),
                      child: SectionTitle('会发送什么'),
                    ),
                    const SizedBox(height: Gap.s),
                    _para(
                      context,
                      '构建记忆会把书的正文一章一章发给 AI，让它阅读并记录。提问时只发需要的内容：'
                      '你正读的段落、与问题相关的笔记和正文片段、以及相关的手记条目（“使用我的随笔”）。'
                      '你写进手记的内容，只有在你点“整理”时才会发送。秘密书架上的书、'
                      '以及设为不让 AI 读的书，永远不会发送。密钥只留在这个应用里，'
                      '不会进入任何备份，包括 Android 自带的备份。',
                    ),
                    if (keys.isNotEmpty) ...[
                      const SizedBox(height: Gap.xl),
                      const AiDataSection(),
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
}

Widget _para(BuildContext context, String text) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: Gap.page),
      child: Text(
        text,
        style: Skin.ui(size: 14, weight: FontWeight.w400, color: Skin.inkSoftOn(context)).copyWith(height: 1.4),
      ),
    );

/// "3,412" or "1.2M".
String tokenCount(int n) {
  if (n < 10000) {
    final s = n.toString();
    return s.length > 3 ? '${s.substring(0, s.length - 3)},${s.substring(s.length - 3)}' : s;
  }
  if (n < 1000000) return '${(n / 1000).round()}k';
  return '${(n / 1000000).toStringAsFixed(n < 10000000 ? 1 : 0)}M';
}

/// "05:30", or "Tue 05:30" when not today.
String wakeTime(DateTime t, {DateTime? now}) {
  final at = now ?? DateTime.now();
  final hm = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  if (t.year == at.year && t.month == at.month && t.day == at.day) return hm;
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return '${days[t.weekday - 1]} $hm';
}

/// What a key's state is, in a few words: working, resting, refused.
(String, Color?) keyStatus(BuildContext context, AiRing ring, AiKey key) {
  final s = ring.stateOf(key.id);
  if (s.refused != null) return ('Refused: ${s.refused}', Theme.of(context).colorScheme.error);
  if (s.restingAt(DateTime.now())) return ('Resting until ${wakeTime(s.restUntil!)}', Skin.accentInkOf(context));
  final today = ring.today(key.id);
  if (today.calls == 0) return ('Ready', null);
  return (
    '${today.calls} ${today.calls == 1 ? 'call' : 'calls'} · ${tokenCount(today.input + today.output)}'
        '${key.dailyCap == null ? '' : ' of ${tokenCount(key.dailyCap!)}'} tokens today',
    null
  );
}

class _KeyRow extends StatelessWidget {
  const _KeyRow({required this.ring, required this.aiKey, required this.onTap});

  final AiRing ring;
  final AiKey aiKey;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final (status, colour) = keyStatus(context, ring, aiKey);
    final jobs = [for (final j in AiJob.values) if (aiKey.models[j] != null) j.label.toLowerCase()];
    return SettingRow(
      icon: Icons.key_rounded,
      title: aiKey.label.isEmpty ? aiKey.provider.label : aiKey.label,
      logName: 'a key',
      subtitle: '${aiKey.provider.label} · ${aiKey.masked}\n'
          '${jobs.isEmpty ? 'No job yet: pick its models' : 'For ${jobs.join(', ')}'}',
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 120),
        child: Text(
          status,
          textAlign: TextAlign.end,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: Skin.meta(context, color: colour),
        ),
      ),
      onTap: onTap,
    );
  }
}

/// Every book with a memory: how far it is built, Build or Pause.
class _Memories extends StatefulWidget {
  const _Memories();

  @override
  State<_Memories> createState() => _MemoriesState();
}

class _MemoriesState extends State<_Memories> {
  List<LibraryEntry>? _books;

  @override
  void initState() {
    super.initState();
    unawaited(MemoryService.instance.booksWithMemory().then((b) {
      if (mounted) setState(() => _books = b);
    }));
  }

  @override
  Widget build(BuildContext context) {
    final books = _books;
    if (books == null || books.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: Gap.page),
          child: SectionTitle('记忆', size: 18),
        ),
        for (final b in books)
          ValueListenableBuilder<BookMemoryState>(
            valueListenable: MemoryService.instance.stateOf(b.id),
            builder: (context, s, _) {
              final busy = s.building || s.build.phase == BuildPhase.resting;
              final left = s.indexed == 0 || s.noted + s.skipped < s.indexed;
              final line = switch (s.build.phase) {
                BuildPhase.running => '正在构建 · 已完成 ${s.noted}/${s.indexed} 章',
                BuildPhase.resting => '等待密钥 · ${wakeTime(s.build.until!)} 继续',
                BuildPhase.paused => '已暂停 · 已完成 ${s.noted}/${s.indexed} 章',
                BuildPhase.failed => '已停止：${s.build.error ?? ''}',
                _ => s.noted == 0
                    ? '尚未构建'
                    : '已完成 ${s.noted}/${s.indexed} 章 · ${s.entities} 个人物、地点与事物',
              } + memorySizeNote(MemoryService.instance.pathOf(b.id));
              return ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: Gap.page),
                title: Text(b.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: Skin.ui(size: 15, weight: FontWeight.w600, color: Skin.inkOn(context))),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(line, style: Skin.meta(context)),
                    if (s.indexed > 0) ...[
                      const SizedBox(height: 4),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(3),
                        child: LinearProgressIndicator(value: s.noted / s.indexed, minHeight: 3),
                      ),
                    ],
                  ],
                ),
                trailing: busy
                    ? IconButton(
                        tooltip: '暂停',
                        icon: const Icon(Icons.pause_rounded),
                        onPressed: () => MemoryService.instance.pause(b.id),
                      )
                    : left && s.noted > 0 && s.leftUnder > 0
                        ? IconButton(
                            tooltip: '继续生成',
                            icon: const Icon(Icons.play_arrow_rounded),
                            onPressed: () => unawaited(MemoryService.instance.build(b.id)),
                          )
                        : null,
              );
            },
          ),
      ],
    );
  }
}

/// How Talk answers: aloud or not, how long, from what, and when it offers
/// a recap.
class _TalkSettings extends StatefulWidget {
  const _TalkSettings();

  @override
  State<_TalkSettings> createState() => _TalkSettingsState();
}

class _TalkSettingsState extends State<_TalkSettings> {
  ListeningPrefs get _p => ListeningPrefs.loaded ?? ListeningPrefs.memory;

  void _set(void Function(ListeningPrefs p) change) {
    setState(() => change(_p));
    _p.save();
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: Gap.page),
            child: SectionTitle('对话', size: 18),
          ),
          SwitchRow(
            title: '在随笔中保留对话',
            subtitle: '对话结束后，这段对话会保存在这本书的手记里',
            value: _p.aiKeepTalks,
            onChanged: (v) => _set((p) => p.aiKeepTalks = v),
          ),
          SwitchRow(
            title: '使用我的随笔',
            subtitle: '与你的问题相关时，对话会读你在这本书手记里写的内容',
            value: _p.aiUseJournal,
            onChanged: (v) => _set((p) => p.aiUseJournal = v),
          ),
          SwitchRow(
            title: '新书默认开启剧透防护',
            subtitle: '你开始记忆的每本书都会按已读内容记忆（每本书都可更改）',
            value: _p.aiGuardNew,
            onChanged: (v) => _set((p) => p.aiGuardNew = v),
          ),
          SwitchRow(
            title: '朗读回答',
            subtitle: '在“与书对话”中，每个回答生成即朗读，书本会暂停等待。'
                'AI chat reads an answer only when you tap Read aloud',
            value: _p.aiSpeak,
            onChanged: (v) => _set((p) => p.aiSpeak = v),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.page, Gap.s, Gap.page, Gap.s),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Eyebrow('回答的长短'),
                const SizedBox(height: Gap.s),
                ChoiceRow<String>(
                  options: const [('short', '短'), ('normal', '中'), ('long', '长')],
                  value: _p.aiLength,
                  onChanged: (v) => _set((p) => p.aiLength = v),
                ),
                const SizedBox(height: Gap.l),
                const Eyebrow('隔多久回到一本书时提示“上次读到…”'),
                const SizedBox(height: Gap.s),
                ChoiceRow<int>(
                  options: const [(0, '从不'), (1, '一天'), (3, '三天'), (7, '一周')],
                  value: _p.aiRecapDays,
                  onChanged: (v) => _set((p) => p.aiRecapDays = v),
                ),
              ],
            ),
          ),
          const SizedBox(height: Gap.s),
          SwitchRow(
            title: 'AI 已知的书本内容',
            subtitle: _p.aiOwnKnowledge
                ? '开：它可以补充自己从别处知道的内容，并会说明。名著可能会被剧透。'
                : '关：只依据 读给我看 给它的内容，名著不会因它的记忆而被剧透。',
            value: _p.aiOwnKnowledge,
            onChanged: (v) => _set((p) => p.aiOwnKnowledge = v),
          ),
          const SizedBox(height: Gap.l),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: Gap.page),
            child: SectionTitle('构建记忆', size: 18),
          ),
          SwitchRow(
            title: '自动构建新章节',
            subtitle: _p.aiAutoNew
                ? '你开始记忆的书，之后下载或新增的章节会自动加入（每本书都可单独更改）'
                : '你开始的记忆只在点“构建”时增长，增长到哪一章由你决定（每本书都可单独更改）',
            value: _p.aiAutoNew,
            onChanged: (v) => _set((p) => p.aiAutoNew = v),
          ),
          SwitchRow(
            title: '读给我看 关闭时也生效',
            subtitle: '大约每小时，你启动的记忆会继续，电量低时不会运行',
            value: _p.aiBackground,
            onChanged: (v) => _background((p) => p.aiBackground = v),
          ),
          if (_p.aiBackground) ...[
            SwitchRow(
              title: '仅 Wi-Fi 时',
              value: _p.aiBackgroundWifi,
              onChanged: (v) => _background((p) => p.aiBackgroundWifi = v),
            ),
            SwitchRow(
              title: '仅充电时',
              value: _p.aiBackgroundCharging,
              onChanged: (v) => _background((p) => p.aiBackgroundCharging = v),
            ),
          ],
        ],
      );

  void _background(void Function(ListeningPrefs p) change) {
    _set(change);
    unawaited(MemoryBackground.apply(_p));
  }
}

/// A job's keys in the order it tries them; hold one to move it.
class _JobOrder extends StatelessWidget {
  const _JobOrder({required this.ring, required this.job});

  final AiRing ring;
  final AiJob job;

  @override
  Widget build(BuildContext context) {
    final keys = ring.forJob(job);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: Gap.page),
          child: SectionTitle(job.label, note: keys.length > 1 ? '按住可调整顺序' : null, size: 18),
        ),
        const SizedBox(height: Gap.xs),
        _para(
          context,
          keys.isEmpty
              ? '${job.about} 还没有密钥为它选模型：打开一个密钥给它指定。'
              : keys.length == 1
                  ? job.about
                  : '${job.about} 从上往下依次尝试。',
        ),
        if (keys.isNotEmpty)
          ReorderableListView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            padding: const EdgeInsets.only(top: Gap.xs),
            onReorderItem: (from, to) {
              final ids = [for (final k in keys) k.id];
              final id = ids.removeAt(from);
              ids.insert(to, id);
              unawaited(ring.reorder(job, ids));
            },
            children: [
              for (final (i, k) in keys.indexed)
                ReorderableDelayedDragStartListener(
                  key: ValueKey(k.id),
                  index: i,
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: Gap.page),
                    leading: CircleAvatar(
                      radius: 13,
                      backgroundColor: Skin.capsuleOn(context),
                      child: Text('${i + 1}', style: Skin.meta(context)),
                    ),
                    title: Text(k.label.isEmpty ? k.provider.label : k.label,
                        style: Skin.ui(size: 15, weight: FontWeight.w600, color: Skin.inkOn(context))),
                    subtitle: Text(k.models[job]!, style: Skin.meta(context)),
                    trailing: keys.length > 1 ? Icon(Icons.drag_handle_rounded, color: Skin.inkSoftOn(context)) : null,
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

/// A key added or changed: its provider, name, address and secret, then,
/// checked, the model it uses for each job.
class KeySheet extends StatefulWidget {
  const KeySheet({super.key, required this.ring, this.editing, this.client});

  final AiRing ring;
  final AiKey? editing;
  final AiClient? client;

  @override
  State<KeySheet> createState() => _KeySheetState();
}

class _KeySheetState extends State<KeySheet> {
  late AiProvider _provider = widget.editing?.provider ?? AiProvider.gemini;
  late final _label = TextEditingController(text: widget.editing?.label ?? '');
  late final _base = TextEditingController(text: widget.editing?.baseUrl ?? _provider.baseUrl);
  late final _secret = TextEditingController(text: widget.editing?.secret ?? '');
  late final _cap = TextEditingController(text: widget.editing?.dailyCap == null ? '' : '${widget.editing!.dailyCap}');
  late final _models = {
    for (final j in AiJob.values) j: TextEditingController(text: widget.editing?.models[j] ?? ''),
  };
  bool _shown = false;
  bool _checking = false;
  List<String>? _offered;
  String? _checkNote;
  bool _checkFailed = false;

  late final AiClient _client = widget.client ?? AiClient(timeout: const Duration(seconds: 30));

  @override
  void dispose() {
    _label.dispose();
    _base.dispose();
    _secret.dispose();
    _cap.dispose();
    for (final c in _models.values) {
      c.dispose();
    }
    if (widget.client == null) _client.close();
    super.dispose();
  }

  void _pick(AiProvider p) {
    setState(() {
      // The address follows the provider, unless the reader wrote their own.
      if (_base.text.isEmpty || AiProvider.values.any((o) => o.baseUrl == _base.text)) _base.text = p.baseUrl;
      _provider = p;
      _offered = null;
      _checkNote = null;
    });
  }

  AiEndpoint get _endpoint =>
      AiEndpoint(baseUrl: _base.text.trim(), key: _secret.text.trim(), model: '', style: _provider.style);

  /// Asks the provider which models the key may use, and fills the jobs it
  /// has none for yet with a likely one.
  Future<void> _check() async {
    if (_secret.text.trim().isEmpty || _base.text.trim().isEmpty) return;
    setState(() {
      _checking = true;
      _checkNote = null;
    });
    try {
      final models = await _client.models(_endpoint);
      if (!mounted) return;
      setState(() {
        _offered = models;
        _checkFailed = false;
        _checkNote = models.isEmpty
            ? '密钥可用，但服务商没有列出模型：请在下面手动填写模型名。'
            : '密钥可用：有 ${models.length} 个模型可选。';
        for (final job in AiJob.values) {
          final c = _models[job]!;
          if (c.text.isEmpty) c.text = suggestModel(_provider, job, models) ?? '';
        }
      });
      // What Talk and the Builder need of the model: tools, and JSON.
      final model = _models[AiJob.talker]!.text.trim();
      if (model.isNotEmpty) {
        final can = await probeModel(_client,
            AiEndpoint(baseUrl: _base.text.trim(), key: _secret.text.trim(), model: model, style: _provider.style));
        if (mounted) setState(() => _checkNote = '${_checkNote ?? ''}\n$can');
      }
    } on AiError catch (e) {
      if (!mounted) return;
      setState(() {
        _checkFailed = true;
        _checkNote = switch (e.kind) {
          AiFailure.refused => '服务商拒绝了这个密钥：${e.message}',
          AiFailure.network => '连不上服务商。手机联网了吗？地址对吗？',
          AiFailure.quota => '密钥可用，但额度暂时用完了。',
          _ => e.message,
        };
      });
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _chooseModel(AiJob job) async {
    final offered = _offered;
    if (offered == null || offered.isEmpty) return;
    final picked = await showModalBottomSheet<String>(
      context: context,
      sheetAnimationStyle: sheetMotion(context),
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _ModelPicker(models: offered, title: job.label),
    );
    if (picked != null && mounted) setState(() => _models[job]!.text = picked);
  }

  bool get _ready => _secret.text.trim().isNotEmpty && Uri.tryParse(_base.text.trim())?.hasScheme == true;

  Future<void> _save() async {
    final models = <AiJob, String>{
      for (final e in _models.entries)
        if (e.value.text.trim().isNotEmpty) e.key: e.value.text.trim(),
    };
    final id = widget.editing?.id ?? 'k${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    final mine = widget.ring.keys.where((k) => k.provider == _provider && k.id != id).length;
    final label = _label.text.trim().isNotEmpty
        ? _label.text.trim()
        : mine == 0
            ? _provider.label
            : '${_provider.label} ${mine + 1}';
    await widget.ring.put(AiKey(
      id: id,
      provider: _provider,
      label: label,
      baseUrl: _base.text.trim(),
      secret: _secret.text.trim(),
      models: models,
      dailyCap: capOf(_cap.text),
    ));
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _remove() async {
    final k = widget.editing;
    if (k == null) return;
    final sure = await confirm(context,
        title: '移除此密钥？',
        body: '读给我看 forgets this key. The memories and chats made with it stay. '
            '这个密钥在服务商那边仍然有效：想彻底删除，请去服务商处删除。',
        action: '移除');
    if (!sure) return;
    await widget.ring.remove(k.id);
    if (mounted) Navigator.of(context).pop();
  }

  /// The providers, one under another, each with what it is good for. The
  /// mark before the chosen one sits in the same place for every row, so
  /// choosing moves nothing (chips that grew a tick when chosen reflowed
  /// the whole row, and the page with it).
  Future<void> _chooseProvider() async {
    final picked = await showModalBottomSheet<AiProvider>(
      context: context,
      sheetAnimationStyle: sheetMotion(context),
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _ProviderPicker(chosen: _provider),
    );
    if (picked != null && picked != _provider && mounted) _pick(picked);
  }

  @override
  Widget build(BuildContext context) {
    final soft = Skin.ui(size: 13.5, weight: FontWeight.w400, color: Skin.inkSoftOn(context)).copyWith(height: 1.45);
    final showModels = [
      for (final job in AiJob.values)
        if (job != AiJob.embedder || _provider.embeds || _provider == AiProvider.custom) job,
    ];
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(Gap.xl, Gap.s, Gap.xl, Gap.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.editing == null ? '添加密钥' : '更改密钥', style: Skin.title(context, size: 22)),
              const SizedBox(height: Gap.s),
              Text('来自你在服务商的账号。仅存本机，从不进入备份。',
                  style: soft),
              const SizedBox(height: Gap.xl),
              FormFields(children: [
                // The provider, as a field like the others: tapped, its list
                // opens over the sheet, so the sheet itself never reflows.
                InkWell(
                  borderRadius: BorderRadius.circular(Radii.row),
                  onTap: () => unawaited(_chooseProvider()),
                  child: InputDecorator(
                    decoration: InputDecoration(
                      labelText: '服务商',
                      helperText: _provider.note,
                      helperMaxLines: 4,
                      suffixIcon: const Icon(Icons.unfold_more_rounded),
                    ),
                    child: Text(_provider.label, style: Skin.ui(size: 16, weight: FontWeight.w500, color: Skin.inkOn(context))),
                  ),
                ),
                TextField(
                  controller: _secret,
                  obscureText: !_shown,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'API 密钥',
                    suffixIcon: IconButton(
                      tooltip: _shown ? '隐藏密钥' : '显示密钥',
                      icon: Icon(_shown ? Icons.visibility_off_outlined : Icons.visibility_outlined),
                      onPressed: () => setState(() => _shown = !_shown),
                    ),
                  ),
                ),
                TextField(
                  controller: _label,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(labelText: '给它起个名字（可选）', hintText: _provider.label),
                ),
                if (_provider == AiProvider.custom || _base.text != _provider.baseUrl)
                  TextField(
                    controller: _base,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(labelText: '地址', hintText: 'https://example.com/v1'),
                  ),
              ]),
              const SizedBox(height: Gap.m),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _ready && !_checking ? () => unawaited(_check()) : null,
                  icon: _checking
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.network_check_rounded, size: 18),
                  label: const Text('检查密钥'),
                ),
              ),
              if (_checkNote != null) ...[
                const SizedBox(height: Gap.s),
                Text(_checkNote!,
                    style: Skin.ui(
                      size: 13,
                      weight: FontWeight.w500,
                      color: _checkFailed ? Theme.of(context).colorScheme.error : Skin.inkSoftOn(context),
                    ).copyWith(height: 1.4)),
              ],
              const SizedBox(height: Gap.xl),
              const Eyebrow('模型：每项任务一个'),
              const SizedBox(height: Gap.m),
              FormFields(children: [
                for (final job in showModels)
                  TextField(
                    controller: _models[job],
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: job.label,
                      hintText: job == AiJob.embedder ? '留空则跳过' : '留空：此项不用',
                      suffixIcon: (_offered?.isNotEmpty ?? false)
                          ? IconButton(
                              tooltip: '为${job.label}选择模型',
                              icon: const Icon(Icons.list_rounded),
                              onPressed: () => unawaited(_chooseModel(job)),
                            )
                          : null,
                    ),
                  ),
                TextField(
                  controller: _cap,
                  keyboardType: TextInputType.text,
                  decoration: const InputDecoration(
                    labelText: '每日上限（按 token，可选）',
                    hintText: '2M、500k，留空表示无',
                    helperText: '达到上限后，密钥休息至午夜。每次调用前检查，因此绝不会超额。',
                    helperMaxLines: 2,
                  ),
                ),
              ]),
              const SizedBox(height: Gap.xl),
              Row(
                children: [
                  if (widget.editing != null)
                    TextButton(
                      onPressed: () => unawaited(_remove()),
                      child: Text('移除', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                    ),
                  const Spacer(),
                  FilledButton(
                    onPressed: _ready ? () => unawaited(_save()) : null,
                    child: const Text('保存'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The providers to choose from, each with its note, found by a search (by
/// name or by what its note says: "free", "Claude"). Every row keeps the
/// same mark slot before its name, filled for the chosen one. "Another
/// service" is always there, last.
class _ProviderPicker extends StatefulWidget {
  const _ProviderPicker({required this.chosen});

  final AiProvider chosen;

  @override
  State<_ProviderPicker> createState() => _ProviderPickerState();
}

class _ProviderPickerState extends State<_ProviderPicker> {
  String _q = '';

  AiProvider get chosen => widget.chosen;

  @override
  Widget build(BuildContext context) {
    final q = _q.trim();
    final shown = [
      for (final p in AiProvider.values)
        if (q.isEmpty || p == AiProvider.custom || wordsMatch('${p.label} ${p.note}', q)) p,
    ];
    return SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.only(bottom: Gap.l + MediaQuery.viewInsetsOf(context).bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SheetHeader('服务商'),
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.xl, 0, Gap.xl, Gap.s),
                child: SearchField(hint: '查找服务商', onChanged: (v) => setState(() => _q = v)),
              ),
              for (final p in shown)
                InkWell(
                  onTap: () => Navigator.of(context).pop(p),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Gap.xl, vertical: 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: 24,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Icon(
                              p == chosen ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                              size: 20,
                              color: p == chosen ? Skin.accentInkOf(context) : Skin.inkFaintOn(context),
                            ),
                          ),
                        ),
                        const SizedBox(width: Gap.l),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(p.label,
                                  style: Skin.ui(
                                      size: 16,
                                      weight: p == chosen ? FontWeight.w700 : FontWeight.w500,
                                      color: Skin.inkOn(context))),
                              const SizedBox(height: 2),
                              Text(p.note,
                                  style: Skin.ui(size: 13, weight: FontWeight.w400, color: Skin.inkSoftOn(context))
                                      .copyWith(height: 1.35)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
  }
}

/// A likely model for [job] among [models]: Mercury's own; for Gemini a
/// Flash-Lite to build, a Flash to talk, its embedding model to search; for
/// 100milionseek a DeepSeek Flash to build.
String? suggestModel(AiProvider provider, AiJob job, List<String> models) {
  if (models.isEmpty) return null;
  bool has(String m, List<String> words) => words.every(m.toLowerCase().contains);
  String? best(bool Function(String m) ok) {
    final fit = models.where(ok).toList();
    if (fit.isEmpty) return null;
    // The newest-looking: the highest version number in the name.
    double version(String m) =>
        RegExp(r'(\d+(?:\.\d+)?)').allMatches(m).map((x) => double.tryParse(x.group(1)!) ?? 0).fold(0.0, math.max);
    fit.sort((a, b) => version(b).compareTo(version(a)));
    return fit.first;
  }

  if (job == AiJob.embedder) return best((m) => has(m, ['embed']));
  bool chat(String m) => !has(m, ['embed']) && !has(m, ['tts']) && !has(m, ['image']) && !has(m, ['audio']);
  switch (provider) {
    case AiProvider.inception:
      return best((m) => has(m, ['mercury']) && !has(m, ['coder']) && chat(m)) ?? best(chat);
    case AiProvider.gemini:
      return job == AiJob.builder
          ? best((m) => has(m, ['flash', 'lite']) && chat(m) && !has(m, ['preview']))
              ?? best((m) => has(m, ['flash']) && chat(m))
          : best((m) => has(m, ['flash']) && !has(m, ['lite']) && chat(m) && !has(m, ['preview']))
              ?? best((m) => has(m, ['flash']) && chat(m));
    case AiProvider.milionseek:
      return job == AiJob.builder
          ? best((m) => has(m, ['deepseek', 'flash']) && chat(m)) ?? best((m) => has(m, ['deepseek']) && chat(m))
          : best((m) => has(m, ['deepseek']) && !has(m, ['flash']) && chat(m))
              ?? best((m) => has(m, ['deepseek']) && chat(m));
    // Claude: Haiku to build (cheap, for a book's many chapters), Opus to
    // talk.
    case AiProvider.anthropic:
      return job == AiJob.builder
          ? (models.contains('claude-haiku-5-5') ? 'claude-haiku-5-5' : best((m) => has(m, ['haiku'])))
          : (models.contains('claude-opus-5-5') ? 'claude-opus-5-5' : best((m) => has(m, ['opus'])));
    case AiProvider.deepseek:
      return job == AiJob.builder ? best((m) => has(m, ['flash']) && chat(m)) : best((m) => has(m, ['pro']) && chat(m));
    case AiProvider.mistral:
      return job == AiJob.builder
          ? best((m) => has(m, ['small', 'latest'])) ?? best((m) => has(m, ['small']) && chat(m))
          : best((m) => has(m, ['large']) && chat(m)) ?? best((m) => has(m, ['medium']) && chat(m));
    case AiProvider.xai:
      return job == AiJob.builder
          ? best((m) => has(m, ['non-reasoning']) && chat(m)) ?? best((m) => has(m, ['grok']) && chat(m))
          : best((m) => has(m, ['grok']) && !has(m, ['build']) && !has(m, ['non-reasoning']) && chat(m));
    case AiProvider.zai || AiProvider.together || AiProvider.fireworks || AiProvider.huggingface || AiProvider.nvidia:
      return job == AiJob.builder
          ? best((m) => has(m, ['flash']) && chat(m))
          : best((m) => (has(m, ['pro']) || has(m, ['glm-5'])) && !has(m, ['flash']) && chat(m)) ??
              best((m) => !has(m, ['flash']) && chat(m));
    case AiProvider.qwen:
      return job == AiJob.builder ? best((m) => has(m, ['flash'])) : best((m) => has(m, ['max'])) ?? best((m) => has(m, ['plus']));
    case AiProvider.cerebras:
      return job == AiJob.builder ? best((m) => has(m, ['qwen'])) : best((m) => has(m, ['gpt-oss'])) ?? best(chat);
    case AiProvider.moonshot:
      return best((m) => has(m, ['k3', 'pro'])) ?? best((m) => has(m, ['kimi']));
    case AiProvider.openrouter || AiProvider.groq || AiProvider.openai || AiProvider.agentrouter || AiProvider.custom:
      return null;
  }
}

class _ModelPicker extends StatefulWidget {
  const _ModelPicker({required this.models, required this.title});

  final List<String> models;
  final String title;

  @override
  State<_ModelPicker> createState() => _ModelPickerState();
}

class _ModelPickerState extends State<_ModelPicker> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final shown = [for (final m in widget.models) if (m.toLowerCase().contains(_q.toLowerCase())) m];
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.7,
      child: Column(
        children: [
          SheetHeader(widget.title, subtitle: '选择模型'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Gap.l),
            child: SearchField(hint: '查找模型', onChanged: (v) => setState(() => _q = v)),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: shown.length,
              itemBuilder: (context, i) => ListTile(
                title: Text(shown[i]),
                onTap: () => Navigator.of(context).pop(shown[i]),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A typed daily limit: "2000000", "2M", "500k", "1.5m" (null: none).
int? capOf(String typed) {
  final t = typed.trim().toLowerCase().replaceAll(',', '').replaceAll(' ', '');
  final m = RegExp(r'^(\d+(?:\.\d+)?)([km]?)$').firstMatch(t);
  if (m == null) return null;
  final n = double.parse(m.group(1)!) * switch (m.group(2)) { 'k' => 1000, 'm' => 1000000, _ => 1 };
  return n < 1 ? null : n.round();
}

/// Whether the model at [to] calls tools and keeps to JSON, as a line for
/// the reader: Talk looks further into a book with tools, and the Builder's
/// notes are JSON.
Future<String> probeModel(AiClient client, AiEndpoint to) async {
  const ping = AiTool(
    name: 'ping',
    description: 'Answer a ping.',
    parameters: {
      'type': 'object',
      'properties': {
        'word': {'type': 'string'},
      },
      'required': ['word'],
    },
  );
  bool? tools, json;
  try {
    final r = await client.chat(to, [aiMessage('user', 'Call the tool ping with the word "hello". Do nothing else.')],
        tools: const [ping], maxTokens: 400);
    tools = r.toolCalls.any((c) => c.name == 'ping');
  } on Object {
    tools = false;
  }
  try {
    final r = await client.chat(to, [aiMessage('user', 'Reply with the JSON object {"ok": true} and nothing else.')],
        json: true, maxTokens: 400);
    final t = r.text.trim().replaceAll(RegExp(r'^```(json)?|```$'), '').trim();
    json = jsonDecode(t) is Map;
  } on Object {
    json = false;
  }
  final m = to.model;
  if (tools && json) return '$m calls tools and writes JSON: Talk and building both work fully.';
  return [
    if (!tools) '$m did not call a tool: Talk answers from what it is given, without looking further.',
    if (!json) "$m did not keep to JSON: building a book's memory may fail with it. Choose another for Building.",
  ].join(' ');
}
