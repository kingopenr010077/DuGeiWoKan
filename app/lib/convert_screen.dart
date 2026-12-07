import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:tomevoice_document/tomevoice_document.dart' show SourceKind;

import 'book_epub.dart';
import 'epub_export.dart' show epubFileName;
import 'folders.dart';
import 'library_store.dart';
import 'ocr.dart' show ScannedPdf;
import 'prefs.dart';
import 'secret_shelf.dart';
import 'speech_service.dart';
import 'theme.dart';
import 'ui.dart';

const _svc = SpeechService();

/// 转换: a book already in the library, or a file picked here, written out as
/// an EPUB 3 — words reflowed the way the reader shows them, pictures kept at
/// their place in the text, chapters kept as its contents.
///
/// EPUB is the format to choose for reading a book aloud while seeing it:
/// its text is real text (so the voice, the place kept and the search work),
/// its pictures are separate files laid where the words say, and every reader
/// opens it — unlike a PDF (a page of shapes, which must be guessed at) or a
/// fixed page image (which cannot reflow at any size).
class ConvertScreen extends StatefulWidget {
  const ConvertScreen({super.key, required this.store});

  final LibraryStore store;

  @override
  State<ConvertScreen> createState() => _ConvertScreenState();
}

class _ConvertScreenState extends State<ConvertScreen> {
  List<LibraryEntry>? _books;
  String _query = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final books = await widget.store.list();
    if (mounted) setState(() => _books = books);
  }

  List<LibraryEntry> get _shown {
    final books = _books ?? const <LibraryEntry>[];
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return books;
    return [
      for (final b in books)
        if (b.title.toLowerCase().contains(q) || b.authors.join(' ').toLowerCase().contains(q)) b,
    ];
  }

  Future<void> _convertFile() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final List<PickedFile> files;
      try {
        files = await _svc.pickDocuments();
      } on Object {
        if (mounted) showSnack(context, '文件选择器打不开。请重试。');
        return;
      }
      if (files.isEmpty || !mounted) return;
      for (final f in files) {
        if (!mounted) return;
        showSnack(context, '正在导入 ${f.name}…');
        final LibraryEntry entry;
        try {
          entry = await widget.store.importFile(f);
        } on Object catch (e) {
          final why = e is ScannedPdf ? '这是扫描版 PDF，请从书库添加它来阅读其中的页面。' : '$e';
          if (mounted) showSnack(context, '${f.name} 读不了：$why', long: true);
          continue;
        }
        if (!mounted) return;
        await convertBookToEpub(context, widget.store, entry);
      }
      await _load();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: DecoratedBox(
          decoration: Skin.groundDecoration(context),
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ScreenTopBar(title: '转换', onBack: () => Navigator.of(context).maybePop()),
                Expanded(
                  child: _books == null
                      ? const Center(child: CircularProgressIndicator(strokeWidth: 2.5))
                      : ListView(
                          padding: const EdgeInsets.fromLTRB(Gap.page, 0, Gap.page, Gap.xxl),
                          children: [
                            Text(
                              '把书库里的书（或从文件导入的书）转成 EPUB：文字按阅读时的段落重排，'
                              '图片留在原来的位置，章节成为目录。比 PDF 更适合边看边读。',
                              style: Skin.ui(size: 14, weight: FontWeight.w400, color: Skin.inkSoftOn(context))
                                  .copyWith(height: 1.5),
                            ),
                            const SizedBox(height: Gap.m),
                            FilledButton.tonalIcon(
                              onPressed: _busy ? null : _convertFile,
                              icon: const Icon(Icons.add_rounded),
                              label: const Text('从文件转换…'),
                            ),
                            const SizedBox(height: Gap.l),
                            TextField(
                              decoration: InputDecoration(
                                hintText: '搜索书名或作者',
                                prefixIcon: const Icon(Icons.search_rounded),
                                filled: true,
                                fillColor: Skin.capsuleOn(context),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(Radii.pill),
                                  borderSide: BorderSide.none,
                                ),
                              ),
                              onChanged: (v) => setState(() => _query = v),
                            ),
                            const SizedBox(height: Gap.m),
                            for (final b in _shown) _row(context, b),
                            if (_shown.isEmpty)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: Gap.xl),
                                child: Text('没有找到书。',
                                    textAlign: TextAlign.center,
                                    style: Skin.ui(size: 15, color: Skin.inkFaintOn(context))),
                              ),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _row(BuildContext context, LibraryEntry b) => InkWell(
        borderRadius: BorderRadius.circular(Radii.row),
        onTap: () => convertBookToEpub(context, widget.store, b),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Gap.s, horizontal: 4),
          child: Row(
            children: [
              Icon(_iconOf(b.source), color: Skin.inkSoftOn(context)),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(b.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Skin.ui(size: 16, weight: FontWeight.w600, color: Skin.inkOn(context))),
                    Text(
                      [
                        _nameOf(b.source),
                        if (b.authors.isNotEmpty) b.authors.join(', '),
                        if (b.wordCount > 0) '${_count(b.wordCount)} 字',
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Skin.ui(size: 13.5, weight: FontWeight.w400, color: Skin.inkFaintOn(context)),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: Skin.inkFaintOn(context)),
            ],
          ),
        ),
      );
}

/// 转成 EPUB: ask where it goes (the folder last used, if any), build the
/// file, save it there and say what was kept.
Future<void> convertBookToEpub(BuildContext context, LibraryStore store, LibraryEntry entry) async {
  if (!await SecretShelf.mayShow(context, store, entry.id) || !context.mounted) return;
  final prefs = ListeningPrefs.loaded ?? ListeningPrefs.memory;
  final known = prefs.exportFolder;
  final name = epubFileName(entry.title);
  final how = await showModalBottomSheet<String>(
    context: context,
    sheetAnimationStyle: sheetMotion(context),
    useSafeArea: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SheetHeader('转换为 EPUB', subtitle: entry.title),
          SheetAction(
            icon: Icons.save_alt_rounded,
            label: known == null ? '选择保存位置' : '保存到 ${known.name}',
            detail: known == null ? '保存到手机上的文件夹或云端硬盘' : name,
            onTap: () => Navigator.pop(ctx, 'save'),
          ),
          if (known != null)
            SheetAction(
              icon: Icons.drive_folder_upload_outlined,
              label: '保存到其他文件夹',
              onTap: () => Navigator.pop(ctx, 'other'),
            ),
          const SizedBox(height: Gap.s),
        ],
      ),
    ),
  );
  if (how == null || !context.mounted) return;
  const folders = Folders();
  var folder = how == 'save' ? known : null;
  Directory? tmp;
  final navigator = Navigator.of(context, rootNavigator: true);
  final making = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: [
            SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)),
            SizedBox(width: Gap.l),
            Expanded(child: Text('正在转换…')),
          ],
        ),
      ),
    ),
  );
  void done() {
    if (making.isActive) navigator.removeRoute(making);
  }

  try {
    folder ??= await folders.pick();
    if (folder == null || !context.mounted) return;
    if (folder.uri != known?.uri) {
      prefs.exportFolder = folder;
      prefs.save();
    }
    unawaited(navigator.push(making));
    tmp = await Directory.systemTemp.createTemp('tv_convert');
    final layout = await store.loadLayout(entry.id);
    final cover = entry.shownCover;
    final out = '${tmp.path}/book.epub';
    final sections = await writeBookEpub((
      book: layout.book,
      imageDir: '${store.bookDir(entry.id)}/img',
      out: out,
      coverPath: cover != null && File(cover).existsSync() ? cover : null,
      made: DateTime.now(),
    ));
    done();
    if (!context.mounted) return;
    if (sections == 0) {
      showSnack(context, '这本书没有可以转换的文字。', long: true);
      return;
    }
    final saved = await folders.copyFile(folder, name, out, mime: 'application/epub+zip');
    if (context.mounted) {
      showSnack(context, '已把 $saved 保存到 ${folder.name}：$sections 节，图片按原位置保留。', long: true);
    }
  } on PlatformException catch (e) {
    if (e.code == 'FOLDER' && prefs.exportFolder?.uri == folder?.uri) {
      prefs.exportFolder = null;
      prefs.save();
    }
    done();
    if (context.mounted) showSnack(context, 'EPUB 保存不了：${e.message ?? e.code}', long: true);
  } on Object catch (e) {
    done();
    if (context.mounted) showSnack(context, 'EPUB 无法生成：$e', long: true);
  } finally {
    done();
    try {
      await tmp?.delete(recursive: true);
    } on FileSystemException {
      // The cache is emptied by Android in time.
    }
  }
}

IconData _iconOf(SourceKind kind) => switch (kind) {
      SourceKind.pdf => Icons.picture_as_pdf_outlined,
      SourceKind.epub => Icons.auto_stories_outlined,
      SourceKind.web => Icons.public_rounded,
      SourceKind.docx => Icons.description_outlined,
      SourceKind.mobi => Icons.tablet_android_outlined,
      SourceKind.djvu => Icons.image_outlined,
      SourceKind.html => Icons.html_rounded,
      _ => Icons.menu_book_outlined,
    };

String _nameOf(SourceKind kind) => switch (kind) {
      SourceKind.pdf => 'PDF',
      SourceKind.epub => 'EPUB',
      SourceKind.web => '网络小说',
      SourceKind.docx => 'Word',
      SourceKind.mobi => 'Kindle',
      SourceKind.djvu => 'DjVu',
      SourceKind.html => 'HTML',
      SourceKind.markdown => 'Markdown',
      SourceKind.text => '文本',
      SourceKind.odt => 'ODT',
      SourceKind.fb2 => 'FB2',
      SourceKind.rtf => 'RTF',
      _ => '书籍',
    };

String _count(int n) => n >= 10000 ? '${(n / 10000).toStringAsFixed(1)} 万' : '$n';
