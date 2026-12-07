import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary, ScrollCacheExtent;
import 'package:tomevoice_audio/tomevoice_audio.dart';

import 'app_update.dart';
import 'auto_backup.dart';
import 'backup_flow.dart';
import 'brand.dart';
import 'categories_screen.dart';
import 'folders.dart';
import 'guide.dart';
import 'ifly_offline.dart';
import 'import_screen.dart';
import 'library_store.dart';
import 'listen_sheet.dart';
import 'journal_questions_screen.dart';
import 'neural_screen.dart';
import 'novel_updates.dart';
import 'own_colours.dart';
import 'own_colours_sheet.dart';
import 'download_queue.dart' show DownloadPace;
import 'play_update.dart';
import 'pdf_engine.dart';
import 'prefs.dart';
import 'problem_report.dart';
import 'relayout.dart';
import 'rules_screen.dart';
import 'scene.dart';
import 'sources/source_engine.dart';
import 'secret_shelf.dart';
import 'sources_screen.dart';
import 'stats_screen.dart' show addWidget;
import 'speech_service.dart';
import 'sync.dart';
import 'sync_screen.dart';
import 'theme.dart';
import 'voice_keys_screen.dart';
import 'ui.dart';
import 'updates.dart';
import 'update_flow.dart';
import 'tap_log_sheet.dart';
import 'voice_log_sheet.dart';
import 'voices.dart';
import 'wallpaper_colours.dart';
import 'store_build.dart';

const _svc = SpeechService();

/// Where this project lives.
const repositoryUrl = 'https://github.com/kingopenr010077/DuGeiWoKan';

/// The project this one was made from, kept on the About page as the GPL
/// asks: the reader may see whose work this is built on.
const originProjectUrl = 'https://github.com/Sayandeep1013/TomeVoice';

/// The Chinese edition this one started from.
const originChineseUrl = 'https://github.com/kingopenr010077/TomeVoice-zh';

/// The privacy policy. There is no site of our own: the repository's README
/// says what stays on the phone and what goes where, which is the same
/// answer every release gives.
const privacyUrl = repositoryUrl;

/// The source code of 读给我看 [version], as an archive: what the GPL asks
/// the Play version to point to, said on its licences page.
String sourceArchiveUrl(String? version) => version == null || version.isEmpty
    ? '$repositoryUrl/archive/refs/heads/main.zip'
    : '$repositoryUrl/archive/refs/tags/v${version.split('+').first}.zip';

/// Settings, grouped the way readers look for them: how it looks, how the
/// page reads, how it sounds, how the library is kept.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.store});

  final LibraryStore store;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> with SingleTickerProviderStateMixin {
  LibraryIndex? _index;
  bool _tellUpdates = true;

  /// Whether there is a secret shelf, open or shut: automatic backups leave
  /// it out unless the reader lets it in.
  bool _secretShelf = false;

  /// A screen that can go faster than 60 Hz, where Steady 60 Hz is offered.
  bool _fastScreen = false;

  /// The screen as it looked before a theme change, fading out over the
  /// screen as it looks now: a true cross-fade, where a theme animation
  /// alone would snap every colour the app draws itself.
  ui.Image? _before;
  final _screen = GlobalKey();
  late final _fade = AnimationController(vsync: this, duration: Motion.page)
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) _forgetBefore();
    });

  ListeningPrefs get _prefs => ListeningPrefs.loaded ?? ListeningPrefs.memory;

  @override
  void initState() {
    super.initState();
    ListeningPrefs.revision.addListener(_rebuild);
    // The wallpaper's theme shows once the phone has said it has colours.
    WallpaperColours.current.addListener(_rebuild);
    unawaited(_loadIndex());
    AppUpdates.enabled(widget.store.root).then((on) {
      if (mounted) setState(() => _tellUpdates = on);
    });
    _svc.fastScreen().then((fast) {
      if (mounted && fast) setState(() => _fastScreen = true);
    });
  }

  @override
  void dispose() {
    _fade.dispose();
    _before?.dispose();
    _findText.dispose();
    _sampleTimer?.cancel();
    ListeningPrefs.revision.removeListener(_rebuild);
    WallpaperColours.current.removeListener(_rebuild);
    super.dispose();
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  Future<void> _loadIndex() async {
    final idx = await widget.store.index();
    final secret = (await widget.store.index(all: true)).categories.any((c) => c.secret);
    if (mounted) {
      setState(() {
        _index = idx;
        _secretShelf = secret;
      });
    }
  }

  void _change(void Function() f) {
    setState(f);
    _prefs.save();
  }

  // Finding a setting: what is typed, the settings list (whose words are
  // read for it), and what matched, each with its section and where it is.
  String _find = '';
  bool _showFound = false;
  final _findText = TextEditingController();
  final _list = GlobalKey();
  List<({String text, String group, Element at})> _found = const [];

  void _onFind(String q) {
    setState(() {
      _find = q;
      _showFound = q.trim().isNotEmpty;
    });
    // Every row built first (the list keeps them all while finding), then
    // read.
    WidgetsBinding.instance.addPostFrameCallback((_) => _collect());
  }

  /// The words of every setting on the screen that hold what was typed,
  /// each once, with the section it is in: read from the settings as they
  /// stand, so a new one is found without being listed anywhere.
  void _collect() {
    if (!mounted) return;
    final q = _find.trim().toLowerCase();
    final root = _list.currentContext as Element?;
    if (root == null || q.isEmpty) {
      setState(() => _found = const []);
      return;
    }
    final out = <({String text, String group, Element at})>[];
    final seen = <String>{};
    void visit(Element e, String group) {
      final w = e.widget;
      if (w is _Found || w is SearchField) return;
      final g = w is _Group ? w.title : group;
      final text = w is Text ? (w.data ?? w.textSpan?.toPlainText()) : null;
      if (text != null && g.isNotEmpty) {
        final t = text.trim();
        if (t.length < 140 && wordsMatch(t, q) && seen.add('$g/$t')) out.add((text: t, group: g, at: e));
      }
      e.visitChildren((c) => visit(c, g));
    }

    root.visitChildren((c) => visit(c, ''));
    // Short ones (a setting's name) before long ones (its explanation).
    out.sort((a, b) => a.text.length.compareTo(b.text.length));
    setState(() => _found = out.take(40).toList());
  }

  /// A match tapped: the list scrolled to it, the matches folded away (the
  /// words stay, so the list keeps its rows and the place holds).
  void _goTo(({String text, String group, Element at}) f) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _showFound = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final at = f.at.mounted ? f.at : _locate(f.text);
      if (at == null) return;
      unawaited(Scrollable.ensureVisible(at,
          alignment: 0.2, duration: Motion.of(context, Motion.page), curve: Motion.out));
    });
  }

  /// The words [text] where they stand in the list now.
  Element? _locate(String text) {
    Element? hit;
    void visit(Element e) {
      if (hit != null || e.widget is _Found) return;
      final w = e.widget;
      if (w is Text && (w.data ?? w.textSpan?.toPlainText())?.trim() == text) {
        hit = e;
        return;
      }
      e.visitChildren(visit);
    }

    (_list.currentContext as Element?)?.visitChildren(visit);
    return hit;
  }

  void _clearFind() {
    _findText.clear();
    _onFind('');
  }

  /// A change of palette or of light and dark, cross-faded.
  void _changeTheme(void Function() f) {
    final boundary = _screen.currentContext?.findRenderObject();
    if (!Motion.reduced(context) && boundary is RenderRepaintBoundary) {
      try {
        final shot = boundary.toImageSync(pixelRatio: MediaQuery.devicePixelRatioOf(context));
        _before?.dispose();
        _before = shot;
        _fade.forward(from: 0);
      } on Object {
        // No picture, no cross-fade: the change still happens.
      }
    }
    _change(f);
  }

  void _forgetBefore() {
    if (!mounted) return;
    setState(() {
      _before?.dispose();
      _before = null;
    });
  }

  /// Your own colours: the editor opens on the ones kept (or where a reader
  /// starts), and what it gives back is kept and shown.
  Future<void> _pickOwn() async {
    final picked = await showOwnColours(context, OwnColours.of(_prefs));
    if (picked == null || !mounted) return;
    _changeTheme(() {
      picked.saveTo(_prefs);
      _prefs.paletteId = 'own';
    });
  }

  /// The designer themes, each drawn as a little page in its own colours;
  /// the one picked is put on, cross-faded, as the swatches above are.
  Future<void> _pickDesigner() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      sheetAnimationStyle: sheetMotion(context),
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => _DesignerSheet(selected: chosenPaletteId(_prefs)),
    );
    if (picked == null || !mounted) return;
    _changeTheme(() => _prefs.paletteId = picked);
  }

  /// What "Light or dark" says of a theme shown only one way.
  String _alwaysSaid(Palette p) {
    final way = p.only == Brightness.dark ? '深色' : '浅色';
    return _prefs.paletteId == 'own' ? '你的配色是$way，与它的页面一致。' : '${p.label}始终是$way。';
  }

  /// Automatic backups on or off. On needs a folder: picked first, and
  /// left off if none is.
  Future<void> _setBackupEvery(BackupEvery every) async {
    if (every != BackupEvery.off && _prefs.backupFolder == null && !await _pickBackupFolder()) return;
    _change(() => _prefs.backupEvery = every.name);
    if (every != BackupEvery.off) unawaited(AutoBackup.runIfDue(widget.store));
  }

  /// The secret shelf in automatic backups, or out of them. In only once the
  /// reader has been told what that means, and said yes.
  Future<void> _setBackupSecret(bool on) async {
    if (on &&
        !await confirm(
          context,
          title: '也备份私密书架吗？',
          body: '自动备份是普通文件。任何拿到备份的人都能打开你私密书架上的书，'
              '并读到你从中保存的内容。',
          action: '备份',
        )) {
      return;
    }
    if (mounted) _change(() => _prefs.backupSecret = on);
  }

  /// The folder backups go to. True if one was picked.
  Future<bool> _pickBackupFolder() async {
    PickedFolder? folder;
    try {
      folder = await const Folders().pick();
    } on PlatformException catch (e) {
      if (mounted) showSnack(context, '这个文件夹用不了：${e.message ?? e.code}');
    }
    if (folder == null || !mounted) return false;
    final picked = folder;
    _change(() => _prefs.backupFolder = picked);
    AutoBackup.problem.value = null;
    // A backup is a plain file, as one saved by hand: let in, the secret
    // shelf's books are in each one (they are left out otherwise).
    if (_prefs.backupSecret && _secretShelf && mounted) {
      showSnack(context, '备份包含你的私密书架。拿到备份的人都能打开其中的书。', long: true);
    }
    return true;
  }

  /// Pick a NovelDokusha backup and bring its web novels into the library.
  Future<void> _importNovelDokusha() => importFromNovelDokusha(context, widget.store);

  Timer? _sampleTimer;

  /// Say a line in the voice you would hear, a moment after the last change
  /// to speed or style, so the change can be judged by ear.
  void _sample() {
    _sampleTimer?.cancel();
    _sampleTimer = Timer(const Duration(milliseconds: 650), () async {
      final catalog = VoiceCatalog.instance;
      await catalog.ensureLoaded();
      final lang = PlatformDispatcher.instance.locale.languageCode;
      final usual = catalog.byName(_prefs.voiceByLanguage[lang]);
      final voice = (usual?.language == lang ? usual?.name : null) ??
          catalog.bestFor(lang)?.name ??
          catalog.bestFor('en')?.name;
      if (voice == null) return;
      try {
        await speakSample(
          voiceName: voice,
          text: '你的书听起来就是这样。',
          settings: _prefs.settingsFor(voice),
          engineId: _prefs.engineId ?? catalog.engineId,
        );
      } on Object {
        // A sample that cannot play is not worth an error.
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final idx = _index;
    final active = SpeechPreset.all.where((p) => p.id == _prefs.presetId).firstOrNull;
    final before = _before;
    return Stack(
      children: [
        RepaintBoundary(key: _screen, child: _body(context, idx, active)),
        if (before != null)
          Positioned.fill(
            child: IgnorePointer(
              child: FadeTransition(
                opacity: ReverseAnimation(_fade.drive(CurveTween(curve: Motion.emphasized))),
                child: RawImage(image: before, fit: BoxFit.fill),
              ),
            ),
          ),
      ],
    );
  }

  Widget _body(BuildContext context, LibraryIndex? idx, SpeechPreset? active) {
    return Scaffold(
      body: Ground(
        child: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ScreenTopBar(title: '设置', onBack: () => Navigator.of(context).maybePop()),
              Expanded(
                child: ListView(
                  key: _list,
                  // While finding, every row is kept built, so its words can
                  // be read and it can be scrolled to.
                  scrollCacheExtent: _find.trim().isEmpty ? null : const ScrollCacheExtent.pixels(100000),
                  // Closer to the screen's edges than other pages: the
                  // cards line up with the back button and the rows inside
                  // them get the room.
                  padding: EdgeInsets.fromLTRB(
                      Gap.m, 0, Gap.m, Gap.xxl + MediaQuery.viewPaddingOf(context).bottom),
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(Gap.xs, Gap.xs, Gap.xs, 0),
                      child: SearchField(
                        hint: '查找设置',
                        controller: _findText,
                        onChanged: _onFind,
                        onClear: _find.isEmpty ? null : _clearFind,
                      ),
                    ),
                    // Always this one place in the list (empty when nothing is
                    // being found), so the rows after it keep theirs.
                    if (_showFound)
                      _Found(
                        found: _found,
                        query: _find.trim(),
                        onPick: _goTo,
                      )
                    else
                      const SizedBox.shrink(),
                    _Group(
                      title: '外观',
                      children: [
                        const SectionTitle('主题'),
                        const SizedBox(height: Gap.m),
                        _PaletteSwatches(
                          selected: chosenPaletteId(_prefs),
                          own: OwnColours.of(_prefs).made.palette,
                          wallpaper: WallpaperColours.palette,
                          onPick: (id) => _changeTheme(() => _prefs.paletteId = id),
                          onOwn: _pickOwn,
                        ),
                        if (_prefs.paletteId == 'own')
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton(onPressed: _pickOwn, child: const Text('更改配色')),
                          ),
                        // The designer themes, apart and folded into one
                        // row: each a reading place or a material, seen in
                        // a picker of previews one tap away.
                        const SizedBox(height: Gap.l),
                        _DesignerRow(
                          selected: chosenPaletteId(_prefs),
                          onOpen: _pickDesigner,
                        ),
                        const SizedBox(height: Gap.l),
                        SwitchRow(
                          title: '取自书籍封面的颜色',
                          subtitle: chosenPalette(_prefs).scene != null
                              ? '场景中关闭：${chosenPalette(_prefs).label} 保留自己的光线'
                              : '每本书取封面的颜色，应用取'
                                  '你正在读的那本书的颜色',
                          value: _prefs.bookColours,
                          padding: EdgeInsets.zero,
                          onChanged: (v) => _changeTheme(() => _prefs.bookColours = v),
                        ),
                        const SizedBox(height: Gap.xl),
                        const SectionTitle('浅色或深色'),
                        const SizedBox(height: Gap.m),
                        if (chosenPalette(_prefs).only == null)
                          ChoiceRow<ThemeMode>(
                            options: const [
                              (ThemeMode.system, '跟随手机'),
                              (ThemeMode.light, '浅色'),
                              (ThemeMode.dark, '深色'),
                            ],
                            value: _prefs.themeMode,
                            onChanged: (m) => _changeTheme(() => _prefs.themeMode = m),
                          )
                        else
                          Text(
                            _alwaysSaid(chosenPalette(_prefs)),
                            style: Skin.ui(size: 14, weight: FontWeight.w400, color: Skin.inkFaintOn(context)),
                          ),
                        const SizedBox(height: Gap.l),
                        SwitchRow(
                          title: '动画',
                          subtitle: !_prefs.animations
                              ? '关闭：所有变化瞬间完成，场景静止'
                              : WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations
                                  ? '本机已关闭：系统设置移除了动画'
                                  : '页面、面板和按压有动效，场景也活起来',
                          value: _prefs.animations,
                          padding: EdgeInsets.zero,
                          onChanged: (v) => _change(() => _prefs.animations = v),
                        ),
                        // Only on a screen faster than 60 Hz that has a
                        // 60 Hz mode too: elsewhere it would do nothing.
                        if (_fastScreen) ...[
                          const SizedBox(height: Gap.l),
                          SwitchRow(
                            title: '稳定 60 赫兹',
                            subtitle: '翻书更流畅；滚动稍欠顺滑，'
                                '还能省一点电',
                            value: _prefs.steady60,
                            padding: EdgeInsets.zero,
                            onChanged: (v) {
                              _change(() => _prefs.steady60 = v);
                              unawaited(_svc.steadyRate(v));
                            },
                          ),
                        ],
                        const SizedBox(height: Gap.l),
                        SwitchRow(
                          title: '图标跟随主题',
                          subtitle: _prefs.iconFollowsTheme
                              ? '应用图标采用这个主题的颜色，离开应用时随之变化'
                              : '关闭：使用经典图标',
                          value: _prefs.iconFollowsTheme,
                          padding: EdgeInsets.zero,
                          onChanged: (v) => _change(() => _prefs.iconFollowsTheme = v),
                        ),
                        if (Skin.sceneOf(context) != null) ...[
                          const SizedBox(height: Gap.l),
                          SwitchRow(
                            title: '页面背后的场景',
                            subtitle: _prefs.sceneOnPage
                                ? '文字背后的场景画面，已调淡以便阅读（与应用的页面底色一致）'
                                : '关闭：阅读页面保持素净',
                            value: _prefs.sceneOnPage,
                            padding: EdgeInsets.zero,
                            onChanged: (v) => _change(() => _prefs.sceneOnPage = v),
                          ),
                        ],
                      ],
                    ),
                    _Group(
                      title: '阅读',
                      children: [
                        ReadingControls(prefs: _prefs, showTheme: false, onChanged: _rebuild),
                      ],
                    ),
                    _Group(
                      title: '随笔',
                      children: [
                        _Link(
                          icon: Icons.edit_note_rounded,
                          title: '随笔问题',
                          subtitle: '写随笔时提问的内容：可更改，可添加自己的',
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(builder: (_) => const JournalQuestionsScreen()),
                          ),
                        ),
                        SwitchRow(
                          title: "Ask at a chapter's end",
                          subtitle: '轻声提示你写下刚读的章节。朗读继续。',
                          value: _prefs.journalAsk,
                          padding: EdgeInsets.zero,
                          onChanged: (v) => _change(() => _prefs.journalAsk = v),
                        ),
                        SwitchRow(
                          title: '采访我',
                          subtitle: '每章结束时朗读会停下，语音问你随笔里的问题，'
                              '你说出的回答会被记下来，然后继续朗读',
                          value: _prefs.journalInterview,
                          padding: EdgeInsets.zero,
                          onChanged: (v) => _change(() => _prefs.journalInterview = v),
                        ),
                      ],
                    ),
                    _Group(
                      title: '收听',
                      children: [
                        const SectionTitle('速度'),
                        const SizedBox(height: Gap.m),
                        SpeedControl(
                          prefs: _prefs,
                          onChanged: ({required bool restart}) {
                            _rebuild();
                            if (restart) _sample();
                          },
                        ),
                        const SizedBox(height: Gap.xl),
                        SwitchRow(
                          title: '离开书籍后继续朗读',
                          subtitle: '返回会回到书库，朗读继续。可以从'
                              '书库里的播放器或通知栏的卡片控制',
                          value: _prefs.keepReading,
                          padding: EdgeInsets.zero,
                          onChanged: (v) => _change(() => _prefs.keepReading = v),
                        ),
                        const ScreenOffRow(),
                        const SizedBox(height: Gap.l),
                        SwitchRow(
                          title: '朗读注释',
                          subtitle: '脚注和尾注按其在书中的位置朗读。'
                              '指向它们的那些小数字不读出来',
                          value: _prefs.notesAloud,
                          padding: EdgeInsets.zero,
                          onChanged: (v) {
                            _change(() => _prefs.notesAloud = v);
                            // A book reading on goes on in the new layout.
                            unawaited(relayReadingBook());
                          },
                        ),
                        const SizedBox(height: Gap.xl),
                        const SectionTitle('样式'),
                        const SizedBox(height: Gap.m),
                        ChoiceRow<String?>(
                          options: [for (final p in SpeechPreset.all) (p.id, p.label)],
                          value: _prefs.presetId,
                          minSegment: 96,
                          onChanged: (id) {
                            final p = SpeechPreset.all.firstWhere((x) => x.id == id);
                            _change(() {
                              _prefs.settings = p.settings;
                              _prefs.presetId = p.id;
                            });
                            _sample();
                          },
                        ),
                        const SizedBox(height: Gap.s),
                        Text(
                          active?.description ?? '自定义：在某本书的“微调”里调整。',
                          style: Skin.ui(size: 13.5, weight: FontWeight.w400, color: Skin.inkFaintOn(context)),
                        ),
                        const SizedBox(height: Gap.l),
                        _Link(
                          icon: Icons.auto_awesome_rounded,
                          title: '自然语音',
                          subtitle: '像真人一样的语音，由你的手机生成',
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(builder: (_) => const NeuralVoicesScreen()),
                          ),
                        ),
                        // ElevenLabs, OpenAI, Google and Azure on the reader's
                        // own keys: added once, here; each book then picks
                        // from their voices.
                        if (!playBuild)
                          _Link(
                            icon: Icons.key_rounded,
                            title: '使用你自己密钥的语音',
                            subtitle: 'ElevenLabs、OpenAI、Google 或 Azure：添加一次密钥，即可为任意书籍选择其语音',
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(builder: (_) => const VoiceKeysScreen()),
                            ),
                          ),
                        _Link(
                          icon: Icons.record_voice_over_outlined,
                          title: '音色',
                          subtitle: '每本书在自己的页面选择语音。'
                              '在手机的语音设置里可以安装更多音色。',
                          onTap: () => _svc.openTtsSettings(),
                        ),
                      ],
                    ),
                    _Group(
                      title: '书库',
                      children: [
                        _Link(
                          icon: Icons.extension_outlined,
                          title: '来源',
                          subtitle: '网络小说的来源：添加书源列表、安装网站',
                          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => SourcesScreen(store: SourceEngine.instance.store),
                          )),
                        ),
                        _Link(
                          icon: Icons.rule_rounded,
                          title: '阅读规则',
                          subtitle: '按你的方式读词、共享词表，以及语音跳过的词',
                          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => RulesScreen(
                              bookTitles: {for (final e in idx?.entries ?? const <LibraryEntry>[]) e.id: e.title},
                            ),
                          )),
                        ),
                        _Link(
                          icon: Icons.lock_outline_rounded,
                          title: '私密书架',
                          subtitle: '仅通过指纹、面容或手机密码才能打开的书',
                          onTap: () async {
                            await showSecretShelfSheet(context, widget.store);
                            // Made, or turned back into an ordinary shelf.
                            await _loadIndex();
                          },
                        ),
                        _Link(
                          icon: Icons.backup_outlined,
                          title: '备份书库',
                          subtitle: '你的书籍、位置、分类和设置合为一个文件',
                          onTap: () => runBackup(context, widget.store),
                        ),
                        _Link(
                          icon: Icons.settings_backup_restore_rounded,
                          title: '恢复备份',
                          subtitle: '来自本机或云端硬盘中的 读给我看 备份',
                          onTap: () => runRestore(context, widget.store),
                        ),
                        const SizedBox(height: Gap.l),
                        const SectionTitle('自动备份'),
                        const SizedBox(height: Gap.m),
                        ChoiceRow<BackupEvery>(
                          options: [for (final e in BackupEvery.values) (e, e.label)],
                          value: BackupEvery.byName(_prefs.backupEvery),
                          onChanged: (e) => unawaited(_setBackupEvery(e)),
                        ),
                        if (BackupEvery.byName(_prefs.backupEvery) != BackupEvery.off) ...[
                          const SizedBox(height: Gap.s),
                          _Link(
                            icon: Icons.folder_outlined,
                            title: _prefs.backupFolder?.name ?? '选择文件夹',
                            subtitle: '备份保存位置，以及 读给我看 打开时何时该备份。'
                                '只保留最近 $autoBackupsKept 份',
                            onTap: () => unawaited(_pickBackupFolder()),
                          ),
                          SwitchRow(
                            title: '使用已下载章节',
                            subtitle: '备份更大；否则恢复后网络小说章节需重新下载',
                            value: _prefs.backupChapters,
                            padding: EdgeInsets.zero,
                            onChanged: (v) => _change(() => _prefs.backupChapters = v),
                          ),
                          if (_secretShelf)
                            SwitchRow(
                              title: '使用私密书架',
                              subtitle: _prefs.backupSecret
                                  ? '拿到备份文件的人都能打开其中的书'
                                  : '不包含：它的书、摘录和阅读位置都不在这些备份里',
                              value: _prefs.backupSecret,
                              padding: EdgeInsets.zero,
                              onChanged: (v) => unawaited(_setBackupSecret(v)),
                            ),
                          _AutoBackupStatus(store: widget.store, prefs: _prefs),
                        ],
                        const SizedBox(height: Gap.s),
                        _Link(
                          icon: Icons.sync_rounded,
                          title: '同步',
                          subtitle: BookSync.on
                              ? '开启：同步阅读位置、摘录和阅读时间'
                              : '关闭。可让多台手机之间，或与 KOReader 之间的阅读位置、摘录保持一致',
                          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => SyncScreen(store: widget.store),
                          )),
                        ),
                        _Link(
                          icon: Icons.download_for_offline_outlined,
                          title: '从其他应用导入',
                          subtitle: '来自 Kindle、Google Play Books、Kobo、KOReader 等平台的书籍与标注',
                          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => ImportScreen(store: widget.store),
                          )),
                        ),
                        _Link(
                          icon: Icons.move_to_inbox_outlined,
                          title: '从 NovelDokusha 导入',
                          subtitle: '从 NovelDokusha 备份（.zip）导入你的网络小说',
                          onTap: _importNovelDokusha,
                        ),
                        const SizedBox(height: Gap.l),
                        const SectionTitle('下载速度'),
                        const SizedBox(height: Gap.m),
                        ChoiceRow<String>(
                          options: [for (final p in DownloadPace.values) (p.name, p.label)],
                          value: DownloadPace.byName(_prefs.downloadPace).name,
                          minSegment: 76,
                          onChanged: (v) => _change(() => _prefs.downloadPace = v),
                        ),
                        const SizedBox(height: Gap.xs),
                        Text(
                          '从网站获取章节的速度，用于下载和记忆。选“快”能更早拿到小说内容，'
                          '但网站可能限速，或暂时拒绝你访问。',
                          style: Skin.ui(size: 13.5, weight: FontWeight.w400, color: Skin.inkFaintOn(context)),
                        ),
                        const SizedBox(height: Gap.l),
                        const SectionTitle('检查新章节'),
                        const SizedBox(height: Gap.m),
                        ChoiceRow<String>(
                          options: [for (final u in UpdateEvery.values) (u.name, u.label)],
                          value: UpdateEvery.byName(_prefs.updateEvery).name,
                          minSegment: 76,
                          onChanged: (v) => _change(() => _prefs.updateEvery = v),
                        ),
                        const SizedBox(height: Gap.xs),
                        Text(
                          '读给我看 打开时会检查书库中的网络小说，频率最多如此。',
                          style: Skin.ui(size: 13.5, weight: FontWeight.w400, color: Skin.inkFaintOn(context)),
                        ),
                        const SizedBox(height: Gap.s),
                        SwitchRow(
                          title: '仅充电时',
                          subtitle: '读给我看 关闭时，仅在充电时检查小说',
                          value: _prefs.checkCharging,
                          padding: EdgeInsets.zero,
                          onChanged: (v) => _change(() => _prefs.checkCharging = v),
                        ),
                        SwitchRow(
                          title: "Only novels I've begun",
                          subtitle: '添加但从未打开的不检查',
                          value: _prefs.checkStartedOnly,
                          padding: EdgeInsets.zero,
                          onChanged: (v) => _change(() => _prefs.checkStartedOnly = v),
                        ),
                        SwitchRow(
                          title: '在 NovelUpdates 上查找',
                          subtitle: NovelUpdates.about,
                          value: _prefs.novelUpdates,
                          padding: EdgeInsets.zero,
                          onChanged: (v) => _change(() => _prefs.novelUpdates = v),
                        ),
                        const SizedBox(height: Gap.l),
                        _Link(
                          icon: Icons.folder_copy_outlined,
                          title: '分类',
                          subtitle: idx?.categories.map((c) => c.name).join(', '),
                          onTap: () async {
                            await Navigator.of(context).push(MaterialPageRoute<void>(
                              builder: (_) => CategoriesScreen(store: widget.store),
                            ));
                            await _loadIndex();
                          },
                        ),
                        const SizedBox(height: Gap.xl),
                        const SectionTitle('PDF 导入'),
                        const SizedBox(height: Gap.m),
                        ChoiceRow<PdfEngine>(
                          options: [for (final e in PdfEngine.values) (e, e.label)],
                          value: _prefs.pdfEngine,
                          minSegment: 84,
                          onChanged: (v) => _change(() => _prefs.pdfEngine = v),
                        ),
                        const SizedBox(height: Gap.s),
                        Text(
                          _prefs.pdfEngine.note,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                color: Theme.of(context).colorScheme.onSurfaceVariant,
                              ),
                        ),
                        if (idx != null && idx.categories.length > 1) ...[
                          const SizedBox(height: Gap.l),
                          const SectionTitle('新书放入'),
                          const SizedBox(height: Gap.m),
                          ChoiceRow<String>(
                            options: [for (final c in idx.categories) (c.id, c.name)],
                            value: idx.defaultCategory,
                            minSegment: 96,
                            onChanged: (id) async {
                              await widget.store.saveCategories(idx.categories, defaultCategory: id);
                              await _loadIndex();
                            },
                          ),
                        ],
                        const SizedBox(height: Gap.xl),
                        const SectionTitle('书籍显示方式'),
                        const SizedBox(height: Gap.m),
                        ChoiceRow<bool>(
                          options: const [(false, '列表'), (true, '封面')],
                          value: _prefs.gridView,
                          onChanged: (v) => _change(() => _prefs.gridView = v),
                        ),
                        const SizedBox(height: Gap.xl),
                        const SectionTitle('排序方式'),
                        const SizedBox(height: Gap.m),
                        ChoiceRow<LibrarySort>(
                          options: [for (final s in LibrarySort.values) (s, s.label)],
                          value: _prefs.sort,
                          minSegment: 84,
                          onChanged: (v) => _change(() => _prefs.sort = v),
                        ),
                      ],
                    ),
                    _Group(
                      title: '主屏幕',
                      children: [
                        for (final (kind, icon, title, sub) in const [
                          ('player', Icons.album_outlined, '正在读', '封面在一圈圆点中，带播放键'),
                          ('playerStamp', Icons.local_post_office_outlined, '正在读 · 邮票', '同样内容，裁成邮票的样子'),
                          ('playerWide', Icons.view_agenda_outlined, '正在读 · 宽版', '封面、章节、进度和播放键'),
                          ('streak', Icons.local_fire_department_outlined, '连续天数', '你的连续阅读天数和本周'),
                          ('streakWide', Icons.grid_view_rounded, '连续天数 · 宽版', '你的连续天数和最近十八周'),
                        ])
                          _Link(icon: icon, title: title, subtitle: sub, onTap: () => addWidget(context, kind)),
                      ],
                    ),
                    _Group(
                      title: '关于',
                      children: [
                        SwitchRow(
                          title: '告知新版本',
                          subtitle: playBuild
                              ? '向 Google Play 查询是否有新版本，并在这里更新'
                              : '每隔几小时向 GitHub 查询是否有新版本',
                          value: _tellUpdates,
                          padding: EdgeInsets.zero,
                          onChanged: (v) {
                            setState(() => _tellUpdates = v);
                            unawaited(AppUpdates.setEnabled(widget.store.root, v));
                          },
                        ),
                        const SizedBox(height: Gap.s),
                        _Link(
                          icon: Icons.tips_and_updates_outlined,
                          title: '再次显示指南',
                          subtitle: '导入书籍、播放、语音与页面',
                          onTap: () => unawaited(showGuide(context)),
                        ),
                        _Link(
                          icon: Icons.school_outlined,
                          title: 'AI 的工作原理',
                          subtitle: '密钥、记忆、对话、图谱与剧透',
                          onTap: () => unawaited(showAiGuide(context)),
                        ),
                        _Link(
                          icon: Icons.info_outline_rounded,
                          title: '关于 读给我看',
                          subtitle: '版本、许可、源代码',
                          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => AboutScreen(root: widget.store.root),
                          )),
                        ),
                      ],
                    ),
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

/// The colour themes, each drawn as a little card of its own ground and
/// accent, in the brightness it would show in now: the five, the
/// wallpaper's where the phone makes one, and the reader's own, which opens
/// its colours.
class _PaletteSwatches extends StatelessWidget {
  const _PaletteSwatches({
    required this.selected,
    required this.own,
    required this.wallpaper,
    required this.onPick,
    required this.onOwn,
  });

  final String selected;
  final Palette own;
  final Palette? wallpaper;
  final ValueChanged<String> onPick;
  final VoidCallback onOwn;

  @override
  Widget build(BuildContext context) {
    final dark = Skin.isDark(context);
    final themes = [
      for (final p in Palette.all)
        if (!Palette.designer.contains(p) && p.scene == null) (p, p.id, p.label),
      if (wallpaper != null) (wallpaper!, 'wallpaper', 'Wallpaper'),
      (own, 'own', '你自己的'),
    ];
    // Rows of as many as fit with their names whole (four on a phone held
    // upright), so none hides off the side.
    return LayoutBuilder(
      builder: (context, box) {
        final across = (box.maxWidth / 72).floor().clamp(4, themes.length);
        return Column(
          children: [
            for (var row = 0; row * across < themes.length; row++) ...[
              if (row > 0) const SizedBox(height: Gap.m),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < across; i++) ...[
                    if (i > 0) const SizedBox(width: Gap.s),
                    Expanded(
                      child: row * across + i < themes.length
                          ? _swatch(context, themes[row * across + i], dark)
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _swatch(BuildContext context, (Palette, String, String) theme, bool dark) {
    final (p, id, label) = theme;
    final b = p.only ?? (dark ? Brightness.dark : Brightness.light);
    final on = id == selected;
    final mine = id == 'own';
    final ink = p.inkFor(b);
    return Semantics(
      button: true,
      selected: on,
      label: mine ? '你自己的颜色' : '$label 主题',
      child: GestureDetector(
        onTap: mine ? onOwn : () => onPick(id),
        child: Column(
          children: [
            AnimatedContainer(
              duration: Motion.of(context, const Duration(milliseconds: 160)),
              height: 76,
              padding: const EdgeInsets.all(7),
              decoration: BoxDecoration(
                gradient: Skin.groundFor(b, p),
                borderRadius: BorderRadius.circular(Radii.row),
                border: Border.all(
                  color: on ? p.accent : Skin.outlineOn(context),
                  width: on ? 2.5 : 1,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FractionallySizedBox(
                    widthFactor: 0.6,
                    child: Container(height: 4, decoration: BoxDecoration(color: ink.withValues(alpha: 0.7), borderRadius: BorderRadius.circular(2))),
                  ),
                  const SizedBox(height: 5),
                  FractionallySizedBox(
                    widthFactor: 0.85,
                    child: Container(height: 4, decoration: BoxDecoration(color: ink.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(2))),
                  ),
                  const Spacer(),
                  Align(
                    alignment: Alignment.bottomRight,
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
                      // Your own opens its colours: a brush until it is chosen.
                      child: on
                          ? Icon(Icons.check_rounded, size: 13, color: p.onAccent)
                          : mine
                              ? Icon(Icons.brush_rounded, size: 11, color: p.onAccent)
                              : null,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.fade,
              softWrap: false,
              style: Skin.ui(
                size: 13,
                weight: on ? FontWeight.w700 : FontWeight.w500,
                color: on ? Skin.inkOn(context) : Skin.inkSoftOn(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The designer themes folded into one row: a strip of their grounds and
/// accents, which one is on (if one is), and a tap to see them all.
class _DesignerRow extends StatelessWidget {
  const _DesignerRow({required this.selected, required this.onOpen});

  final String selected;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final dark = Skin.isDark(context);
    final on = [...Palette.scenes, ...Palette.designer].where((p) => p.id == selected).firstOrNull;
    return Semantics(
      button: true,
      label: on == null ? '设计师主题' : '设计师主题，当前为${on.label}',
      excludeSemantics: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onOpen,
          borderRadius: BorderRadius.circular(Radii.row),
          child: Ink(
            padding: const EdgeInsets.fromLTRB(Gap.m, Gap.m, Gap.s, Gap.m),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(Radii.row),
              border: Border.all(color: on == null ? Skin.outlineOn(context) : on.accent, width: on == null ? 1 : 2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('设计师主题',
                              style: Skin.ui(size: 16, weight: FontWeight.w600, color: Skin.inkOn(context))),
                          const SizedBox(height: 2),
                          Text(
                            on == null
                                ? '${Palette.scenes.length} 种场景（从地牢到太阳），另有 '
                                    '${Palette.designer.length} 种配色。点一下查看。'
                                : '当前为${on.label}。点一下查看其他主题。',
                            style: Skin.ui(size: 13.5, weight: FontWeight.w400, color: Skin.inkFaintOn(context)),
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right_rounded, color: Skin.inkFaintOn(context)),
                  ],
                ),
                const SizedBox(height: Gap.m),
                // The scenes, each a glimpse of its place: by night, then by
                // day.
                for (final (row, places) in [
                  (0, [for (final p in Palette.scenes) if (!p.scene!.light) p]),
                  (1, [for (final p in Palette.scenes) if (p.scene!.light) p]),
                ]) ...[
                  if (row > 0) const SizedBox(height: Gap.xs),
                  Padding(
                    padding: const EdgeInsets.only(right: Gap.s),
                    child: Row(
                      children: [
                        for (final (i, p) in places.indexed) ...[
                          if (i > 0) const SizedBox(width: Gap.xs),
                          Expanded(child: _sceneChip(context, p, p.id == selected)),
                        ],
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: Gap.xs),
                Padding(
                  padding: const EdgeInsets.only(right: Gap.s),
                  child: Row(
                    children: [
                      for (final (i, p) in Palette.designer.indexed) ...[
                        if (i > 0) const SizedBox(width: Gap.xs),
                        Expanded(child: _chip(context, p, dark, p.id == selected)),
                      ],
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

  /// A scene's backdrop, small.
  Widget _sceneChip(BuildContext context, Palette p, bool on) => Container(
        height: 40,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(Radii.chip / 1.5),
          border: Border.all(color: on ? p.accent : Skin.outlineOn(context), width: on ? 2 : 1),
        ),
        child: ScenePreview(p.scene!),
      );

  /// One theme's ground with its accent, small.
  Widget _chip(BuildContext context, Palette p, bool dark, bool on) {
    final b = dark ? Brightness.dark : Brightness.light;
    return Container(
      height: 26,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        gradient: Skin.groundFor(b, p),
        borderRadius: BorderRadius.circular(Radii.chip / 1.5),
        border: Border.all(color: on ? p.accent : Skin.outlineOn(context), width: on ? 2 : 1),
      ),
      child: Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
      ),
    );
  }
}

/// The designer themes, two across, each drawn as a little page of its own
/// colours in the brightness it would show in now: its ground, a page with
/// lines of its type, an accent word, and the player bar with its play
/// button; under it the name and what it is made of. Picking one gives its
/// id back.
class _DesignerSheet extends StatelessWidget {
  const _DesignerSheet({required this.selected});

  final String selected;

  @override
  Widget build(BuildContext context) {
    final b = Skin.isDark(context) ? Brightness.dark : Brightness.light;
    final themes = Palette.designer;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader('设计师主题', subtitle: b == Brightness.dark ? '按深色显示，与现在一样' : '按浅色显示，与现在一样'),
          Flexible(
            child: ListView(
              shrinkWrap: true,
              padding: EdgeInsets.fromLTRB(
                  Gap.l, 0, Gap.l, Gap.xl + MediaQuery.viewPaddingOf(context).bottom),
              children: [
                // Scenes first: a place drawn behind every screen.
                const Padding(
                  padding: EdgeInsets.only(left: Gap.xs, bottom: Gap.s),
                  child: Eyebrow('场景'),
                ),
                for (var row = 0; row * 2 < Palette.scenes.length; row++) ...[
                  if (row > 0) const SizedBox(height: Gap.l),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = 0; i < 2; i++) ...[
                        if (i > 0) const SizedBox(width: Gap.m),
                        Expanded(
                          child: row * 2 + i < Palette.scenes.length
                              ? _scenePreview(context, Palette.scenes[row * 2 + i])
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ],
                  ),
                ],
                const Padding(
                  padding: EdgeInsets.fromLTRB(Gap.xs, Gap.xl, 0, Gap.s),
                  child: Eyebrow('颜色'),
                ),
                for (var row = 0; row * 2 < themes.length; row++) ...[
                  if (row > 0) const SizedBox(height: Gap.l),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (var i = 0; i < 2; i++) ...[
                        if (i > 0) const SizedBox(width: Gap.m),
                        Expanded(
                          child: row * 2 + i < themes.length
                              ? _preview(context, themes[row * 2 + i], b)
                              : const SizedBox.shrink(),
                        ),
                      ],
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// A scene as it would look: a glimpse of its backdrop, a cover in its
  /// frame and the player on its panel; its name and what it is made of.
  Widget _scenePreview(BuildContext context, Palette p) {
    final scene = p.scene!;
    final on = p.id == selected;
    // Its own node (container): alone in its row (an odd count), a tile's
    // was merged into the row's, as wide as the screen, and a tap on its
    // middle missed it.
    return Semantics(
      container: true,
      button: true,
      selected: on,
      label: '${p.label}场景',
      excludeSemantics: true,
      child: GestureDetector(
        onTap: () => Navigator.of(context).pop(p.id),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              height: 190,
              clipBehavior: Clip.antiAlias,
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Radii.row),
                border: Border.all(color: on ? p.accent : Skin.outlineOn(context), width: on ? 2.5 : 1),
              ),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(Radii.row), color: p.night.last),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ScenePreview(scene),
                  // A book in the scene's frame.
                  Positioned(
                    left: Gap.m,
                    top: Gap.xl,
                    width: 44,
                    height: 66,
                    child: CustomPaint(
                      foregroundPainter: CoverFramePainter(scene, 4),
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(4),
                          gradient: const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Color(0xFF2A4232), Color(0xFF0A120D)],
                          ),
                        ),
                      ),
                    ),
                  ),
                  // The player, on its panel.
                  Positioned(
                    left: Gap.s,
                    right: Gap.s,
                    bottom: Gap.s,
                    height: 34,
                    child: DecoratedBox(
                      decoration: ScenePanel(scene, radius: BorderRadius.circular(17), lit: true),
                      child: Row(
                        children: [
                          const SizedBox(width: Gap.m),
                          Expanded(
                            child: FractionallySizedBox(
                              alignment: Alignment.centerLeft,
                              widthFactor: 0.7,
                              child: Container(
                                height: 4,
                                decoration: BoxDecoration(
                                  color: p.nightInk.withValues(alpha: 0.6),
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ),
                          ),
                          Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
                            child: Icon(on ? Icons.check_rounded : Icons.play_arrow_rounded, size: 15, color: p.onAccent),
                          ),
                          const SizedBox(width: Gap.s),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: Gap.s),
            Text(
              p.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Skin.ui(size: 14.5, weight: on ? FontWeight.w700 : FontWeight.w600, color: Skin.inkOn(context)),
            ),
            Text(
              () {
                // Topography follows light and dark; the others are one way.
                final way = p.nightScene != null ? '浅色或深色' : '固定${scene.light ? '浅色' : '深色'}';
                return on ? '正在使用 · $way' : '${scene.note.replaceFirst(', by day', '')} · $way';
              }(),
              maxLines: 2,
              style: Skin.ui(size: 12.5, weight: FontWeight.w400, color: Skin.inkFaintOn(context)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _preview(BuildContext context, Palette p, Brightness b) {
    final on = p.id == selected;
    final ink = p.inkFor(b);
    final faint = p.inkFaintFor(b);
    final page = b == Brightness.dark ? p.nightSheet : p.daySheet;
    final bar = b == Brightness.dark ? p.nightCapsule : p.dayCapsule;
    final word = b == Brightness.dark ? p.accentSoft : p.accentDeep;
    Widget line(double w, Color c) => FractionallySizedBox(
          widthFactor: w,
          child: Container(height: 4, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(2))),
        );
    return Semantics(
      button: true,
      selected: on,
      label: '${p.label}主题',
      excludeSemantics: true,
      child: GestureDetector(
        onTap: () => Navigator.of(context).pop(p.id),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              height: 150,
              padding: const EdgeInsets.all(Gap.s),
              decoration: BoxDecoration(
                gradient: Skin.groundFor(b, p),
                borderRadius: BorderRadius.circular(Radii.row),
                border: Border.all(color: on ? p.accent : Skin.outlineOn(context), width: on ? 2.5 : 1),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // The page, with its heading, lines and the word being read.
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(Gap.s, Gap.s, Gap.s, 0),
                      decoration: BoxDecoration(
                        color: page.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(Radii.chip),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          line(0.5, ink.withValues(alpha: 0.85)),
                          const SizedBox(height: 7),
                          line(0.95, faint.withValues(alpha: 0.6)),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Expanded(flex: 3, child: line(1, faint.withValues(alpha: 0.6))),
                              const SizedBox(width: 3),
                              Expanded(flex: 2, child: line(1, word)),
                              const SizedBox(width: 3),
                              Expanded(flex: 2, child: line(1, faint.withValues(alpha: 0.6))),
                            ],
                          ),
                          const SizedBox(height: 4),
                          line(0.8, faint.withValues(alpha: 0.6)),
                          const SizedBox(height: 4),
                          line(0.9, faint.withValues(alpha: 0.6)),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: Gap.s),
                  // The player bar: a title line and the play button.
                  Container(
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: Gap.s),
                    decoration: BoxDecoration(color: bar, borderRadius: BorderRadius.circular(15)),
                    child: Row(
                      children: [
                        Expanded(child: line(0.7, ink.withValues(alpha: 0.6))),
                        const SizedBox(width: Gap.s),
                        Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(color: p.accent, shape: BoxShape.circle),
                          child: Icon(on ? Icons.check_rounded : Icons.play_arrow_rounded,
                              size: 14, color: p.onAccent),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: Gap.s),
            Text(
              p.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Skin.ui(
                size: 14.5,
                weight: on ? FontWeight.w700 : FontWeight.w600,
                color: Skin.inkOn(context),
              ),
            ),
            Text(
              on ? '正在使用' : (Palette.designerNotes[p.id] ?? ''),
              maxLines: 2,
              style: Skin.ui(size: 12.5, weight: FontWeight.w400, color: Skin.inkFaintOn(context)),
            ),
          ],
        ),
      ),
    );
  }
}

/// When the last automatic backup was made, or why it could not be, and
/// Back up now.
class _AutoBackupStatus extends StatelessWidget {
  const _AutoBackupStatus({required this.store, required this.prefs});

  final LibraryStore store;
  final ListeningPrefs prefs;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge([AutoBackup.problem, AutoBackup.running]),
        builder: (context, _) {
          final problem = AutoBackup.problem.value;
          final last = prefs.lastBackup;
          final said = AutoBackup.running.value
              ? '正在备份…'
              : problem ??
                  (last == null
                      ? '还没有做过备份。'
                       : '上次备份 ${MaterialLocalizations.of(context).formatMediumDate(last)} '
                          '${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(last))}.');
          return Row(
            children: [
              Expanded(
                child: Text(
                  said,
                  style: Skin.ui(
                    size: 13.5,
                    weight: problem == null ? FontWeight.w400 : FontWeight.w600,
                    color: problem == null ? Skin.inkFaintOn(context) : Skin.inkOn(context),
                  ),
                ),
              ),
              TextButton(
                onPressed: AutoBackup.running.value ? null : () => unawaited(AutoBackup.backUpNow(store)),
                child: const Text('立即备份'),
              ),
            ],
          );
        },
      );
}

/// A titled card of settings.
class _Group extends StatelessWidget {
  const _Group({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: Gap.l),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: Gap.xs, bottom: Gap.s),
              child: Eyebrow(title),
            ),
            Container(
              padding: const EdgeInsets.all(Gap.l + 2),
              // A scene theme's stone tablet, wood or hull plate.
              decoration: Skin.panel(
                context,
                BoxDecoration(
                  color: Skin.capsuleOn(context),
                  borderRadius: BorderRadius.circular(Radii.card),
                  border: Border.all(color: Skin.outlineOn(context)),
                ),
              ),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
            ),
          ],
        ),
      );
}

/// A row that opens something.
class _Link extends StatelessWidget {
  const _Link({required this.icon, required this.title, required this.onTap, this.subtitle});

  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        borderRadius: BorderRadius.circular(Radii.row),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.s),
          child: Row(
            children: [
              Icon(icon, color: Skin.inkSoftOn(context)),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: Skin.ui(size: 16, weight: FontWeight.w600, color: Skin.inkOn(context))),
                    if (subtitle != null)
                      Text(subtitle!,
                          style: Skin.ui(size: 13.5, weight: FontWeight.w400, color: Skin.inkFaintOn(context))),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: Skin.inkFaintOn(context)),
            ],
          ),
        ),
      );
}

/// Phone makers known to stop apps reading in the background in ways of
/// their own, beyond Android's battery saving (dontkillmyapp.com ranks them):
/// the name the phone goes by, and the maker's page there. Brand first: a
/// Redmi is made by Xiaomi. Null for the rest (Pixel, Nothing and others that
/// behave as Android does; dontkillmyapp.com has no page for Honor, whose
/// apps the Huawei page covers).
({String name, String page})? aggressiveMaker(String maker, String brand) {
  const pages = {
    'xiaomi': ('Xiaomi', 'xiaomi'),
    'redmi': ('Redmi', 'xiaomi'),
    'poco': ('POCO', 'xiaomi'),
    'samsung': ('Samsung', 'samsung'),
    'oppo': ('OPPO', 'oppo'),
    'realme': ('realme', 'realme'),
    'oneplus': ('OnePlus', 'oneplus'),
    'vivo': ('vivo', 'vivo'),
    'iqoo': ('iQOO', 'vivo'),
    'huawei': ('Huawei', 'huawei'),
    'honor': ('Honor', 'huawei'),
  };
  for (final key in [brand.trim().toLowerCase(), maker.trim().toLowerCase()]) {
    final hit = pages[key];
    if (hit != null) return (name: hit.$1, page: hit.$2);
  }
  return null;
}

/// Settings > Listening: whether Android lets 读给我看 read on with the
/// screen off (and go on downloading chapters and building memories), and
/// the way to its setting (the phone's own question, or its list of apps).
/// Below it, "Keeps stopping?": on phones whose makers stop apps in ways of
/// their own as well, a line to the maker's page on dontkillmyapp.com,
/// which says what else to turn off; on others, while battery saving is
/// on, the same line naming the usual makers. Nothing shows where the phone
/// cannot say (tests).
class ScreenOffRow extends StatefulWidget {
  const ScreenOffRow({super.key});

  @override
  State<ScreenOffRow> createState() => _ScreenOffRowState();
}

class _ScreenOffRowState extends State<ScreenOffRow> {
  ({bool exempt, String maker, String brand})? _status;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    // Back from Android's setting: show what it says now.
    _life = AppLifecycleListener(onResume: () => unawaited(_load()));
    unawaited(_load());
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final status = await _svc.batteryStatus();
    if (mounted) setState(() => _status = status);
  }

  Future<void> _open() async {
    // The Play build may not ask to be left out of battery saving: the
    // list of apps opens, for the reader to change it there.
    if (!await _svc.openBatterySettings(request: !playBuild) && mounted) {
      showSnack(context, '这台手机没有 读给我看 能打开的电池设置。');
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    if (status == null) return const SizedBox.shrink();
    final maker = aggressiveMaker(status.maker, status.brand);
    return Padding(
      padding: const EdgeInsets.only(top: Gap.l),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Link(
            icon: status.exempt ? Icons.bedtime_outlined : Icons.battery_alert_outlined,
            title: '熄屏后继续朗读',
            subtitle: status.exempt
                ? '已放行：省电策略不会打扰 读给我看'
                : playBuild
                    ? '熄屏后，省电策略可能停掉朗读、下载和记忆构建。'
                        '点这里，在列表里找到 读给我看，设为“不受限制”'
                    : '熄屏后，省电策略可能停掉朗读、下载和记忆构建。'
                        '点这里允许 读给我看 后台运行',
            onTap: _open,
          ),
          if (maker != null || !status.exempt)
            // In line with the row's text, under its icon's gap.
            Padding(
              padding: const EdgeInsets.only(left: 38),
              child: Semantics(
                link: true,
                child: InkWell(
                  borderRadius: BorderRadius.circular(Radii.row),
                  onTap: () => _svc.openUrl('https://dontkillmyapp.com/${maker?.page ?? ''}'),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: Gap.xs),
                    child: Text(
                      maker != null
                          ? '总是被停掉？${maker.name} 手机还有自己的限制方式：'
                              'dontkillmyapp.com/${maker.page}'
                          : '总是被停掉？Nothing、小米、三星、一加等品牌的手机还有各自的限制方式：'
                              'dontkillmyapp.com',
                      style: Skin.ui(size: 13.5, weight: FontWeight.w400, color: Skin.inkFaintOn(context)),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The app, its version, its licence and the licences of what it is made of.
class AboutScreen extends StatefulWidget {
  const AboutScreen({super.key, this.root});

  /// The library folder, where the update check keeps its state.
  final Directory? root;

  @override
  State<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends State<AboutScreen> {
  String? _version;
  bool _checking = false;
  bool? _autoInstall;

  /// The 讯飞 offline voices this install carries: null while asked.
  bool? _iflyAvailable;
  String? _iflyError;

  Future<void> _checkForUpdate() async {
    final root = widget.root;
    if (root == null || _checking) return;
    setState(() => _checking = true);
    if (playBuild) {
      final info = await PlayUpdates.check();
      if (mounted) setState(() => _checking = false);
      if (!mounted) return;
      if (info == null) {
        showSnack(context, 'Google Play 没有给出结果。请检查网络，或到 Play 商店里看看。');
      } else if (info.available || info.downloaded) {
        unawaited(offerPlayUpdate(context, info));
      } else {
        showSnack(context, '已经是最新版的 读给我看。');
      }
      return;
    }
    try {
      final update = await AppUpdates.check(root, force: true);
      if (!mounted) return;
      if (update == null) {
        showSnack(context, '已经是最新版 读给我看。');
      } else {
        unawaited(offerUpdate(context, update));
      }
    } on Object {
      if (mounted) showSnack(context, '连不上 GitHub。请检查网络。');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _svc.appVersion().then((v) {
      if (mounted) setState(() => _version = v);
    });
    final root = widget.root;
    if (root != null) {
      AppUpdates.autoInstall(root).then((on) {
        if (mounted) setState(() => _autoInstall = on);
      });
    }
    // The 讯飞 engine is asked once, so this page can say plainly whether
    // the voices are in this install (the 32-bit build has none).
    IflyOffline.instance.load().then((_) {
      if (mounted) {
        setState(() {
          _iflyAvailable = IflyOffline.instance.available;
          _iflyError = IflyOffline.instance.error;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: DecoratedBox(
          decoration: Skin.groundDecoration(context),
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ScreenTopBar(title: '关于', onBack: () => Navigator.of(context).maybePop()),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(Gap.page, Gap.l, Gap.page, Gap.xxl),
                    children: [
                      const Center(child: BrandMark(size: 84)),
                      const SizedBox(height: Gap.l),
                      Text('读给我看',
                          textAlign: TextAlign.center,
                          style: Skin.heading(context, size: 38, weight: FontWeight.w500)),
                      Text('任何书，都能朗读。',
                          textAlign: TextAlign.center,
                          style: Skin.title(context, size: 18, italic: true, weight: FontWeight.w400,
                              color: Skin.inkSoftOn(context))),
                      const SizedBox(height: Gap.s),
                      Text(
                        _version == null ? '' : '版本 $_version',
                        textAlign: TextAlign.center,
                        style: Skin.meta(context),
                      ),
                      const SizedBox(height: Gap.xl),
                      Text(
                        '用手机上的语音朗读 EPUB、PDF、Word、MOBI 等格式，全程在设备上完成。'
                        '没有账号，没有云。按 GPL-3.0 自由软件发布。',
                        textAlign: TextAlign.center,
                        style: Skin.ui(size: 15, weight: FontWeight.w400, color: Skin.inkSoftOn(context))
                            .copyWith(height: 1.5),
                      ),
                      const SizedBox(height: Gap.xl),
                      // 原始来源：GPL-3.0 要求保留原作者的署名与出处。
                      Padding(
                        padding: const EdgeInsets.only(left: 4, bottom: Gap.xs),
                        child: Text('来源与致谢', style: Skin.label(context, size: 13)),
                      ),
                      _Link(
                        icon: Icons.auto_stories_rounded,
                        title: '原始项目 TomeVoice',
                        subtitle: 'Sayandeep1013/TomeVoice · GPL-3.0 · 本应用在其基础上修改',
                        onTap: () => _svc.openUrl(originProjectUrl),
                      ),
                      _Link(
                        icon: Icons.translate_rounded,
                        title: '中文版起点 TomeVoice-zh',
                        subtitle: 'kingopenr010077/TomeVoice-zh',
                        onTap: () => _svc.openUrl(originChineseUrl),
                      ),
                      const SizedBox(height: Gap.m),
                      Padding(
                        padding: const EdgeInsets.only(left: 4, bottom: Gap.xs),
                        child: Text('本应用', style: Skin.label(context, size: 13)),
                      ),
                      if (!playBuild)
                        _Link(
                          icon: Icons.code_rounded,
                          title: '源代码',
                          subtitle: 'github.com/kingopenr010077/DuGeiWoKan',
                          onTap: () => _svc.openUrl(repositoryUrl),
                        ),
                      // The 讯飞 voices are inside the APK: say whether this
                      // install has them, so a missing voice is not a guess.
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: Gap.s, horizontal: 4),
                        child: Row(
                          children: [
                            Icon(Icons.record_voice_over_outlined, color: Skin.inkSoftOn(context)),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _iflyAvailable == null
                                        ? '讯飞离线引擎：检查中…'
                                        : _iflyAvailable!
                                            ? '讯飞离线引擎：可用（17 个音色）'
                                            : '讯飞离线引擎：不可用',
                                    style: Skin.ui(size: 16, weight: FontWeight.w600, color: Skin.inkOn(context)),
                                  ),
                                  Text(
                                    _iflyAvailable == null
                                        ? '正在确认这版安装包是否内置离线声音'
                                        : _iflyAvailable!
                                            ? '17 个音色已内置，无需联网，也无需另外安装'
                                            : _iflyError ?? '这版安装包没有内置引擎：32 位版不提供，请安装 64 位版',
                                    style: Skin.ui(size: 13.5, weight: FontWeight.w400, color: Skin.inkFaintOn(context)),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      _Link(
                        icon: Icons.privacy_tip_outlined,
                        title: '隐私',
                        subtitle: '哪些留在手机上，哪些发送到哪里',
                        onTap: () => _svc.openUrl(privacyUrl),
                      ),
                      _Link(
                        icon: Icons.bug_report_outlined,
                        title: '报告问题',
                        subtitle: playBuild
                            ? '看看它会说出的每个字，然后自己用邮件发送'
                            : '看看它会说出的每个字，然后自己在 GitHub 上提交',
                        onTap: () => unawaited(showProblemReport(context)),
                      ),
                      _Link(
                        icon: Icons.graphic_eq_rounded,
                        title: '语音日志',
                        subtitle: '对于卡顿或出错的语音：记录其表现，供你分享',
                        onTap: () => unawaited(showVoiceLog(context)),
                      ),
                      _Link(
                        icon: Icons.touch_app_outlined,
                        title: '点击日志',
                        subtitle: '对于需要反复点击的按钮：记录你的点击，供你分享',
                        onTap: () => unawaited(showTapLog(context)),
                      ),
                      _Link(
                        icon: Icons.gavel_rounded,
                        title: '开源许可',
                        subtitle: '读给我看 使用的字体与库',
                        onTap: () => showLicensePage(
                          context: context,
                          applicationName: '读给我看',
                          applicationVersion: _version,
                          applicationLegalese: playBuild
                              ? 'GPL-3.0。本版本的源代码：${sourceArchiveUrl(_version)}'
                              : 'GPL-3.0',
                        ),
                      ),
                      // Opens the app, asks GitHub, and (when on) comes down
                      // by itself: no tap here needed.
                      if (widget.root != null)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: Gap.s, horizontal: 4),
                          child: Row(
                            children: [
                              Icon(Icons.download_for_offline_outlined, color: Skin.inkSoftOn(context)),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('打开应用时自动更新',
                                        style: Skin.ui(size: 16, weight: FontWeight.w600, color: Skin.inkOn(context))),
                                    Text(
                                      '发现新版本就自动测速、下载并调起安装；安装时 Android 仍会确认一次',
                                      style: Skin.ui(size: 13.5, weight: FontWeight.w400, color: Skin.inkFaintOn(context)),
                                    ),
                                  ],
                                ),
                              ),
                              Switch(
                                value: _autoInstall ?? true,
                                onChanged: _autoInstall == null
                                    ? null
                                    : (on) async {
                                        final root = widget.root;
                                        if (root == null) return;
                                        setState(() => _autoInstall = on);
                                        await AppUpdates.setAutoInstall(root, on);
                                      },
                              ),
                            ],
                          ),
                        ),
                      // Last of all: the one row that goes looking for a
                      // newer 读给我看.
                      if (widget.root != null)
                        _Link(
                          icon: Icons.system_update_outlined,
                          title: _checking ? '检查中…' : '检查更新',
                          subtitle: playBuild ? '新版本来自 Google Play' : '新版本发布在 GitHub',
                          onTap: _checkForUpdate,
                        ),
                      // No Support row until there is a page to point it
                      // at: a row that did nothing on a tap read as broken.
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
}

/// What a setting search found: each match's words and the section it is
/// in, a tap scrolling to it; or that nothing matched.
class _Found extends StatelessWidget {
  const _Found({required this.found, required this.query, required this.onPick});

  final List<({String text, String group, Element at})> found;
  final String query;
  final ValueChanged<({String text, String group, Element at})> onPick;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: Gap.s),
        child: Material(
          color: Skin.capsuleOn(context),
          shape: Skin.cardShape(context, Radii.row + 4),
          clipBehavior: Clip.antiAlias,
          child: found.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(Gap.l),
                  child: Text('没有找到“$query”相关的设置。', style: Skin.meta(context)),
                )
              : Column(
                  children: [
                    for (final f in found)
                      InkWell(
                        onTap: () => onPick(f),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: 12),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(f.text,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: Skin.ui(size: 15, weight: FontWeight.w500, color: Skin.inkOn(context))),
                                    const SizedBox(height: 2),
                                    Text(f.group.toUpperCase(), style: Skin.meta(context, size: 11)),
                                  ],
                                ),
                              ),
                              Icon(Icons.arrow_forward_rounded, size: 18, color: Skin.inkSoftOn(context)),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      );
}
