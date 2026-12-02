import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tomevoice_document/tomevoice_document.dart'
    show EncryptedDocumentException, ParseException, UnsupportedDocumentException;

import 'catalogues_screen.dart';
import 'highlight_import.dart';
import 'library_store.dart';
import 'noveldokusha_import.dart';
import 'ocr.dart' show ScannedPdf;
import 'sources/source_engine.dart';
import 'speech_service.dart';
import 'theme.dart';
import 'ui.dart';

const _svc = SpeechService();

/// Bringing books and highlights from other reading apps and shops.
///
/// Most shops sell books locked to their own apps (DRM), and 读给我看
/// never unlocks a book. So for each place this says, plainly, what can
/// come out of it and how, then takes what comes: book files (EPUB, PDF and
/// the rest), and highlights, which are put into the books they belong to.
class ImportScreen extends StatelessWidget {
  const ImportScreen({super.key, required this.store, this.onBooks});

  final LibraryStore store;

  /// Pick book files and add them as the library does (its shelf shows
  /// them arriving). Without it, they are added here.
  final Future<void> Function()? onBooks;

  Future<void> _books(BuildContext context) async {
    final add = onBooks;
    if (add != null) {
      Navigator.of(context).pop();
      await add();
      return;
    }
    await importBookFiles(context, store);
  }

  @override
  Widget build(BuildContext context) {
    final soft = Skin.ui(size: 14, weight: FontWeight.w400, color: Skin.inkSoftOn(context)).copyWith(height: 1.45);
    return Scaffold(
      body: DecoratedBox(
        decoration: Skin.groundDecoration(context),
        child: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ScreenTopBar(title: '从其他应用导入', onBack: () => Navigator.of(context).maybePop()),
              Expanded(
                child: ListView(
                  padding: EdgeInsets.fromLTRB(Gap.page, 0, Gap.page, Gap.xxl + MediaQuery.viewPaddingOf(context).bottom),
                  children: [
                    Text(
                      '多数书店出售的书籍都带 DRM 锁，只能在自家应用阅读，读给我看 从不解锁任何书。'
                      '每种来源能导出什么、怎么导出：',
                      style: soft,
                    ),
                    const SizedBox(height: Gap.l),
                    const SectionTitle('书籍'),
                    _Source(
                      name: 'Kindle',
                      steps: const [
                        '部分 Kindle 书在作者允许的情况下可以下载为 EPUB 或 PDF：在 amazon.com 的“内容与设备 → 图书”里，'
                            '点书的“更多操作 → 下载 EPUB（或 PDF）”。',
                        '自己发送到 Kindle 的文档：内容与设备 → 文档 → 操作 → 下载。',
                        '其他 Kindle 书被锁定在 Kindle 上，无法导出。',
                        '如果下载的是 .zip，请先在文件管理里解压，再选择里面的 EPUB。',
                      ],
                      action: '选择下载好的书',
                      onTap: () => unawaited(_books(context)),
                    ),
                    _Source(
                      name: 'Google Play Books',
                      steps: const [
                        '在 play.google.com：书库 → 图书 → 书的菜单（⋮）→ 导出 → 下载 EPUB（或 PDF）。'
                            '你自己上传的书会按原样导出。',
                        '如果得到的是 .acsm 文件，说明出版社把这本书作为锁定销售：这里打不开。',
                      ],
                      action: 'Choose the downloaded books',
                      onTap: () => unawaited(_books(context)),
                    ),
                    _Source(
                      name: 'Kobo',
                      steps: const [
                        '在 kobo.com：我的账户 → 我的图书 → 书的“操作 → 下载”。没有 DRM 的书会下载为 EPUB；'
                            '得到 .acsm 就说明它有锁。',
                      ],
                      action: 'Choose the downloaded books',
                      onTap: () => unawaited(_books(context)),
                    ),
                    _Source(
                      name: 'AO3、Calibre 和其他文件',
                      steps: const [
                        'AO3：在作品页上点“Download → EPUB”。',
                        'Calibre：把书的文件复制到手机上，或者开启 Calibre 的内容服务器，'
                            '在“书库目录”里添加（http://你的电脑:8080/opds）。',
                        '任何 EPUB、PDF、DjVu、Word、无 DRM 的 MOBI/AZW、FB2、RTF、HTML 或文本文件。',
                      ],
                      action: '选择书籍文件',
                      onTap: () => unawaited(_books(context)),
                      second: '书库目录',
                      onSecond: () => Navigator.of(context).push(MaterialPageRoute<void>(
                        builder: (_) => CataloguesScreen(store: store),
                      )),
                    ),
                    _Source(
                        name: 'NovelDokusha',
                        steps: const [
                          '在 NovelDokusha 里：设置 → 备份 → 创建备份。它会保存一个 .zip：你的网络小说、'
                              '阅读位置和已下载的章节。',
                        ],
                        action: '选择备份文件',
                        onTap: () => unawaited(importFromNovelDokusha(context, store)),
                      ),
                    const SizedBox(height: Gap.l),
                    const SectionTitle('标注和笔记'),
                    Text(
                      '每处标注都会以引用形式连同笔记放入对应书籍的相应句子处。'
                      '请先添加这些书；找不到对应书籍或属于其他版本的标注会被说明并略过。',
                      style: soft,
                    ),
                    const SizedBox(height: Gap.m),
                    _Source(
                      name: 'Kindle 标注',
                      steps: const [
                        '用数据线把 Kindle 连到电脑（或手机），复制里面的 '
                            'documents/My Clippings.txt。这台 Kindle 上做过的所有标注和笔记都在里面。',
                        '在手机 Kindle 应用里做的标注不在其中：那里的“笔记本”可以分享，但目前还不能在这里读取。',
                      ],
                      action: '选择 My Clippings.txt',
                      onTap: () => unawaited(_highlights(context, store, _Kind.kindle)),
                    ),
                    _Source(
                      name: 'KOReader 标注',
                      steps: const [
                        'KOReader 会在每本书旁边保留一个以书名加 .sdr 命名的文件夹。把里面的 '
                            '元数据文件（EPUB 是 metadata.epub.lua）复制到手机上；一次选多个也行。',
                      ],
                      action: '选择元数据文件',
                      onTap: () => unawaited(_highlights(context, store, _Kind.koreader)),
                    ),
                    _Source(
                      name: 'Kobo 标注',
                      steps: const [
                        '用数据线把 Kobo 连到电脑（或手机），从隐藏的 .kobo 文件夹里复制 '
                            'KoboReader.sqlite。这台 Kobo 上做过的所有标注和笔记都在里面，'
                            '包括自带的书和你添加的书。',
                        '从 kobo.com 导出的标注是文本格式：请看下一项。',
                      ],
                      action: '选择 KoboReader.sqlite',
                      onTap: () => unawaited(_highlights(context, store, _Kind.kobo)),
                    ),
                    _Source(
                      name: '来自 kobo.com 的 Kobo 标注（.txt、.md）',
                      steps: const [
                        '在 kobo.com：我的图书，然后为这本书“导出标注”，选文本（.txt）或 Markdown（.md）。'
                            '它的 PDF 和 HTML 导出这里不支持。',
                        'Kobo 没有公开这些文件的格式，所以本阅读器尽量宽容地读取：'
                            '每一段是一条标注，以“Note:”开头的行是它的笔记，'
                            '顶部的标题（或文件名）就是书名。',
                        '如果文件导入得不对，可以在“关于 → 报告问题”里告诉我们。',
                      ],
                      action: '选择 .txt 或 .md 文件',
                      onTap: () => unawaited(_highlights(context, store, _Kind.koboText)),
                    ),
                    _Source(
                      name: 'Google Play 图书标注',
                      steps: const [
                        '在 Play 图书里：点你的头像 → Play 图书设置，打开“将笔记、标注和'
                            '书签保存到 Google 云端硬盘”。每本书会在“Play Books Notes”文件夹里'
                            '对应一个 Google 文档（之前就有笔记的书，在再次添加笔记后才会补全）。',
                        '在 Google 文档里打开这本书的文档，选择“文件 → 下载 → Microsoft Word（.docx）或 Markdown（.md）”，'
                            '然后在这里选择那个文件。',
                      ],
                      action: '选择下载的文档',
                      onTap: () => unawaited(_highlights(context, store, _Kind.playBooks)),
                    ),
                    _Source(
                      name: 'Libby 标注',
                      steps: const [
                        '在 Libby 里：书架 → 这本书（已归还的用时间线）→ 阅读历程 → 操作 → 导出'
                            '阅读数据 → 数据。它会保存一个 .json 文件，包含这本书的标注和笔记。',
                        '它的表格导出也能读取：请看下一项。',
                      ],
                      action: '选择 .json 文件',
                      onTap: () => unawaited(_highlights(context, store, _Kind.libby)),
                    ),
                    _Source(
                      name: 'Libby 表格（.csv）',
                      steps: const [
                        '在 Libby 里：这本书的阅读历程 → 操作 → 导出阅读数据 → 表格 → 标注。'
                            '它会保存一个 .csv 文件，包含这本书的标注和笔记。',
                        'Libby 没有公开它的列名，所以本阅读器尽量宽容地读取：按名称识别'
                            '（Highlight 或 Quote、Note、Chapter、Date）。书名取自文件内容，'
                            '内容没有就用文件名。',
                        '如果文件导入得不对，可以在“关于 → 报告问题”里告诉我们。',
                      ],
                      action: '选择 .csv 文件',
                      onTap: () => unawaited(_highlights(context, store, _Kind.libbySheet)),
                    ),
                    _Source(
                      name: '任意标注表格（.csv）',
                      steps: const [
                        '一个包含标注文字列的 .csv，列名可以是 Highlight、Quote、Text 或 Passage。'
                            '名为 Note、Chapter、Location 或 Page、Date、Title、Author 的列也会用上；'
                            '其他列忽略。Readwise 的导出可以直接使用。',
                        '没有 Title 列时，书名取自文件名（如 Dune.csv）。',
                        '列与列之间用逗号、分号或制表符都可以。',
                      ],
                      action: 'Choose the .csv file',
                      onTap: () => unawaited(_highlights(context, store, _Kind.sheet)),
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

enum _Kind { kindle, koreader, kobo, koboText, playBooks, libby, libbySheet, sheet }

/// Highlights from [kind]'s files, picked, put into the library's books.
Future<void> _highlights(BuildContext context, LibraryStore store, _Kind kind) async {
  final List<PickedFile> files;
  try {
    files = await _svc.pickDocuments();
  } on Object {
    if (context.mounted) showSnack(context, '文件选择器打不开。请重试。');
    return;
  }
  if (files.isEmpty || !context.mounted) return;
  final found = <ForeignHighlight>[];
  String? problem;
  for (final f in files) {
    try {
      found.addAll(switch (kind) {
        _Kind.kindle => parseKindleClippings(await File(f.path).readAsString()),
        _Kind.koreader => parseKoreaderSidecar(await File(f.path).readAsString(), fileName: f.name),
        _Kind.kobo => readKoboDatabase(f.path),
        _Kind.koboText => parseHighlightsText(decodeHighlightFile(await File(f.path).readAsBytes()), fileName: f.name),
        _Kind.playBooks => parsePlayBooksNotes(await File(f.path).readAsBytes(), fileName: f.name),
        _Kind.libby => parseLibbyJourney(await File(f.path).readAsString()),
        _Kind.libbySheet ||
        _Kind.sheet =>
          parseHighlightsCsv(decodeHighlightFile(await File(f.path).readAsBytes()), fileName: f.name),
      });
    } on HighlightFileException catch (e) {
      problem = files.length > 1 ? '${f.name}: ${e.message}' : e.message;
    } on Object {
      // Not text: said below if nothing came of any.
    }
  }
  if (!context.mounted) return;
  if (found.isEmpty) {
    showSnack(
      context,
      problem ??
          switch (kind) {
            _Kind.kindle => '这个文件里没有标注。它应该是 Kindle 的 documents 文件夹里的 My Clippings.txt。',
            _Kind.koreader => '这个文件里没有标注。它应该是书的 .sdr 文件夹里的 metadata….lua 文件。',
            _Kind.kobo => '这个文件里没有标注。它应该是 Kobo 的 .kobo 文件夹里的 KoboReader.sqlite。',
            _Kind.koboText => '这个文件里没有标注。它应该是 kobo.com 的“导出标注”保存的 .txt 或 .md 文件。',
            _Kind.playBooks => '这个文件里没有标注。它应该是下载为 .docx 或 .md 的 Play 图书笔记文档。',
            _Kind.libby => '这个文件里没有标注。它应该是 Libby 的“导出阅读数据”保存的 .json 文件。',
            _Kind.libbySheet => '这个文件里没有标注。它应该是 Libby 的“导出阅读数据”里的标注 .csv。',
            _Kind.sheet => '这个文件里没有标注。它应该是一个包含标注文字列的 .csv。',
          },
      long: true,
    );
    return;
  }
  // A file that names no book, and whose name says none either.
  final unnamed = found.where((h) => h.title.trim().isEmpty).length;
  if (unnamed == found.length) {
    showSnack(
      context,
      '这个文件没有说明标注来自哪本书。请把它重命名为书名，保留原扩展名'
      '（如 Dune.csv、Dune.txt），然后重新选择。',
      long: true,
    );
    return;
  }
  found.removeWhere((h) => h.title.trim().isEmpty);
  final report = await _withProgress(
    context,
    'Placing ${found.length} highlights…',
    (progress) => importHighlights(store, found,
        onProgress: (title, done, total) => progress.value = '$title (${done + 1} of $total)'),
  );
  if (report != null && context.mounted) {
    showSnack(
      context,
      [
        report.summary,
        if (unnamed > 0) '$unnamed ${unnamed == 1 ? 'highlight did' : 'highlights did'} not say their book.',
        if (problem != null) problem,
      ].join(' '),
      long: true,
    );
  }
}

/// [work] under a dialog that says what it is doing; null if it failed
/// (said in a snack bar).
Future<T?> _withProgress<T>(BuildContext context, String first, Future<T> Function(ValueNotifier<String>) work) async {
  final progress = ValueNotifier<String>(first);
  final nav = Navigator.of(context, rootNavigator: true);
  unawaited(showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('正在导入'),
        content: Row(
          children: [
            const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
            const SizedBox(width: Gap.l),
            Expanded(child: ValueListenableBuilder<String>(valueListenable: progress, builder: (_, v, __) => Text(v))),
          ],
        ),
      ),
    ),
  ));
  try {
    return await work(progress);
  } on Object catch (e) {
    if (context.mounted) showSnack(context, e is PlatformException ? (e.message ?? e.code) : '$e', long: true);
    return null;
  } finally {
    nav.pop();
    progress.dispose();
  }
}

/// Book files picked and added to the library, saying how it went (from
/// Settings; the library adds them itself, showing them arrive).
Future<void> importBookFiles(BuildContext context, LibraryStore store) async {
  final List<PickedFile> files;
  try {
    files = await _svc.pickDocuments();
  } on Object {
    if (context.mounted) showSnack(context, '文件选择器打不开。请重试。');
    return;
  }
  if (files.isEmpty || !context.mounted) return;
  final failures = <String>[];
  var added = 0;
  await _withProgress(context, 'Adding ${files.length == 1 ? files.first.name : '${files.length} books'}…', (progress) async {
    for (final (i, f) in files.indexed) {
      progress.value = '${f.name} (${i + 1} of ${files.length})';
      try {
        await store.importFile(f);
        added++;
      } on Object catch (e) {
        final message = switch (e) {
          ScannedPdf() => '这是一个扫描版 PDF：请从书库添加它来阅读其中页面。',
          UnsupportedDocumentException(:final message) => message,
          EncryptedDocumentException(:final message) => message,
          ParseException(:final message) => message,
          PlatformException(:final message, :final code) => message ?? code,
          _ => '$e',
        };
        failures.add(files.length > 1 ? '${f.name}: $message' : message);
      }
    }
  });
  if (!context.mounted) return;
  showSnack(
    context,
    [
      if (added > 0) '已把${added == 1 ? '这本书' : ' $added 本书'}加入你的书库。',
      ...failures.take(2),
    ].join(' '),
    long: true,
  );
}

/// Web novels from a NovelDokusha backup (.zip): details, chapter lists,
/// places and downloaded chapters.
Future<void> importFromNovelDokusha(BuildContext context, LibraryStore store) async {
  final List<PickedFile> files;
  try {
    files = await _svc.pickDocuments();
  } on Object catch (e) {
    debugPrint('File picker failed: $e');
    if (context.mounted) showSnack(context, '文件选择器打不开。请重试。');
    return;
  }
  if (files.isEmpty || !context.mounted) return;
  final report = await _withProgress(context, 'Reading the backup…', (progress) async {
    final json = await _svc.readNovelDokushaBackup(files.first.path);
    return importNovelDokushaJson(store, SourceEngine.instance.store, json,
        onProgress: (title, done, total) => progress.value = '$title (${done + 1} of $total)');
  });
  if (report == null || !context.mounted) return;
  showSnack(
    context,
    report.novels == 0
        ? '这个备份里没有网络小说。'
        : '已导入 ${report.novels} 本小说，'
            '包含 ${report.chapters} 个已下载章节。'
            '${report.unmatched.isEmpty ? '' : ' 请为 ${report.unmatched.join('、')} 安装书源，才能获取新章节。'}',
    long: true,
  );
}

/// One place to import from: its name, how to get what it gives out, and
/// what to do with that.
class _Source extends StatefulWidget {
  const _Source({required this.name, required this.steps, this.action, this.onTap, this.second, this.onSecond});

  final String name;
  final List<String> steps;
  final String? action;
  final VoidCallback? onTap;
  final String? second;
  final VoidCallback? onSecond;

  @override
  State<_Source> createState() => _SourceState();
}

class _SourceState extends State<_Source> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final faint = Skin.ui(size: 13.5, weight: FontWeight.w400, color: Skin.inkSoftOn(context)).copyWith(height: 1.45);
    return Padding(
      padding: const EdgeInsets.only(bottom: Gap.s),
      child: Material(
        color: Skin.capsuleOn(context),
        shape: Skin.cardShape(context, Radii.row),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              onTap: () => setState(() => _open = !_open),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.l, vertical: Gap.m),
                child: Row(
                  children: [
                    Expanded(child: Text(widget.name, style: Skin.label(context, size: 16, color: Skin.inkOn(context)))),
                    AnimatedRotation(
                      turns: _open ? 0.5 : 0,
                      duration: Motion.of(context, Motion.quick),
                      curve: Motion.out,
                      child: Icon(Icons.expand_more_rounded, color: Skin.inkSoftOn(context)),
                    ),
                  ],
                ),
              ),
            ),
            AnimatedSize(
              duration: Motion.of(context, Motion.standard),
              curve: Motion.out,
              alignment: Alignment.topCenter,
              child: !_open
                  ? const SizedBox(width: double.infinity)
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(Gap.l, 0, Gap.l, Gap.m),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (i, step) in widget.steps.indexed)
                            Padding(
                              padding: const EdgeInsets.only(bottom: Gap.s),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SizedBox(
                                    width: 22,
                                    child: Text('${i + 1}', style: Skin.meta(context, color: Skin.accentInkOf(context))),
                                  ),
                                  Expanded(child: Text(step, style: faint)),
                                ],
                              ),
                            ),
                          if (widget.action != null || widget.second != null)
                            Wrap(
                              alignment: WrapAlignment.end,
                              spacing: Gap.s,
                              children: [
                                if (widget.second != null)
                                  OutlinedButton(onPressed: widget.onSecond, child: Text(widget.second!)),
                                if (widget.action != null)
                                  FilledButton(onPressed: widget.onTap, child: Text(widget.action!)),
                              ],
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
