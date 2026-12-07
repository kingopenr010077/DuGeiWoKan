import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:tomevoice_document/tomevoice_document.dart' show Block, BlockRole, Book, Section;

import 'library_store.dart';

/// What [writeBookEpub] needs, carried across to its isolate as plain data.
typedef BookEpubJob = ({
  Book book,
  String imageDir,
  String out,
  String? coverPath,
  DateTime made,
});

/// Write [job]'s book as an EPUB 3 at its `out`, off the UI thread. How many
/// sections went in (an empty one is left out). None: nothing is left at
/// `out`, as a book with no section is no EPUB.
Future<int> writeBookEpub(BookEpubJob job) => Isolate.run(() => writeBookEpubSync(job));

/// [writeBookEpub] on this thread: the zip streamed to the file a chapter at
/// a time, `mimetype` first and stored as it is (as EPUB requires), then the
/// container, the package (OPF), the contents (nav and an NCX), the cover,
/// the pictures, and one XHTML page per section.
///
/// A picture the book shows from `<book>/img/` goes in as it is, at its place
/// in the text: this is what keeps a converted PDF's figures, charts and
/// illustrations with the words around them.
int writeBookEpubSync(BookEpubJob job) {
  final book = job.book;
  final pages = <({String title, String href})>[];
  final images = <({String id, String href, String type})>[];
  final zip = ZipFileEncoder()..create(job.out, modified: job.made);
  try {
    final mime = ascii.encode('application/epub+zip');
    zip.addArchiveFile(ArchiveFile.noCompress('mimetype', mime.length, mime));
    zip.addArchiveFile(ArchiveFile.string('META-INF/container.xml', _container));
    zip.addArchiveFile(ArchiveFile.string('OEBPS/style.css', _style));
    String? coverHref;
    final coverPath = job.coverPath;
    if (coverPath != null) {
      try {
        final bytes = File(coverPath).readAsBytesSync();
        final ext = _imageExt(bytes);
        if (ext != null) {
          coverHref = 'cover$ext';
          zip.addArchiveFile(ArchiveFile.bytes('OEBPS/$coverHref', bytes));
        }
      } on FileSystemException {
        coverHref = null;
      }
    }
    final language = _languageOf(book);
    for (final s in book.sections) {
      final html = _sectionXhtml(
        s,
        title: s.displayTitle,
        language: language,
        imageHref: (b) {
          final name = b.image;
          if (name == null) return null;
          try {
            final file = File('${job.imageDir}/${imageFileName(name)}');
            if (!file.existsSync()) return null;
            final bytes = file.readAsBytesSync();
            final ext = _imageExt(bytes);
            if (ext == null) return null;
            final n = images.length + 1;
            final href = 'images/fig-$n$ext';
            zip.addArchiveFile(ArchiveFile.bytes('OEBPS/$href', bytes));
            images.add((id: 'img$n', href: href, type: _imageType(ext)));
            return href;
          } on Object {
            // A picture that cannot be read is one the page does without.
            return null;
          }
        },
      );
      if (html == null) continue;
      final href = 'text/s${(pages.length + 1).toString().padLeft(4, '0')}.xhtml';
      zip.addArchiveFile(ArchiveFile.string('OEBPS/$href', html));
      pages.add((title: s.displayTitle.isEmpty ? '第 ${pages.length + 1} 节' : s.displayTitle, href: href));
    }
    final title = book.metadata.title.trim().isEmpty ? '未命名' : book.metadata.title;
    zip.addArchiveFile(ArchiveFile.string('OEBPS/nav.xhtml', _nav(title, language, pages)));
    zip.addArchiveFile(ArchiveFile.string('OEBPS/toc.ncx', _ncx('urn:tomevoice:${book.id}', title, pages)));
    zip.addArchiveFile(ArchiveFile.string(
      'OEBPS/content.opf',
      _opf(
        identifier: 'urn:tomevoice:${book.id}',
        title: title,
        authors: book.metadata.authors,
        language: language,
        publisher: book.metadata.publisher,
        description: book.metadata.description,
        modified: job.made,
        pages: pages,
        images: images,
        cover: coverHref,
      ),
    ));
  } finally {
    zip.closeSync();
  }
  if (pages.isEmpty) {
    try {
      File(job.out).deleteSync();
    } on FileSystemException {
      // Never made.
    }
  }
  return pages.length;
}

/// One section as an XHTML page: its heading, paragraphs, lists, quotes and
/// pictures in the order the reader shows them. Null when there is nothing
/// to put on the page.
String? _sectionXhtml(
  Section s, {
  required String title,
  required String language,
  required String? Function(Block block) imageHref,
}) {
  final hasText = s.blocks.any((b) => b.text.trim().isNotEmpty);
  final hasImage = s.blocks.any((b) => b.image != null);
  if (!hasText && !hasImage) return null;
  final out = StringBuffer()..write(_head(_x(title), language));
  out.write('<section epub:type="chapter">\n');
  final first = s.blocks.indexWhere((b) => b.text.trim().isNotEmpty);
  var headed = first < 0 || s.blocks[first].role != BlockRole.heading;
  if (headed && title.trim().isNotEmpty) out.write('<h1>${_x(title)}</h1>\n');
  var list = false;
  for (final b in s.blocks) {
    final text = b.text.trim();
    if (b.image != null) {
      final href = imageHref(b);
      if (href != null) {
        if (list) {
          out.write('</ul>\n');
          list = false;
        }
        out.write('<figure><img src="../$href" alt=""');
        if (b.imageWidth case final w? when w > 0) out.write(' width="$w"');
        if (b.imageHeight case final h? when h > 0) out.write(' height="$h"');
        out.write('/>');
        if (text.isNotEmpty) out.write('<figcaption>${_lines(text)}</figcaption>');
        out.write('</figure>\n');
      }
      continue;
    }
    if (text.isEmpty) continue;
    final body = _lines(text);
    if (b.role == BlockRole.listItem) {
      if (!list) out.write('<ul>\n');
      list = true;
      out.write('<li>$body</li>\n');
      continue;
    }
    if (list) {
      out.write('</ul>\n');
      list = false;
    }
    switch (b.role) {
      case BlockRole.heading:
        out.write(headed ? '<h2>$body</h2>\n' : '<h1>$body</h1>\n');
        headed = true;
      case BlockRole.quote:
        out.write('<blockquote><p>$body</p></blockquote>\n');
      case BlockRole.code:
        out.write('<pre>${_x(text)}</pre>\n');
      case BlockRole.footnote:
        out.write('<p class="note">$body</p>\n');
      case BlockRole.caption || BlockRole.figure:
        out.write('<p class="caption">$body</p>\n');
      case BlockRole.pageNumber || BlockRole.runningHeader:
        break;
      default:
        out.write('<p>$body</p>\n');
    }
  }
  if (list) out.write('</ul>\n');
  out.write('</section>\n</body>\n</html>\n');
  return out.toString();
}

String _languageOf(Book book) {
  final l = book.metadata.language?.trim();
  return l == null || l.isEmpty ? 'zh' : l;
}

String _x(String s) {
  final out = StringBuffer();
  for (final r in s.runes) {
    if (r == 0x26) {
      out.write('&amp;');
    } else if (r == 0x3C) {
      out.write('&lt;');
    } else if (r == 0x3E) {
      out.write('&gt;');
    } else if (r == 0x22) {
      out.write('&quot;');
    } else if (r == 0x9 || r == 0xA || r == 0xD || (r >= 0x20 && r <= 0xD7FF) || (r >= 0xE000 && r <= 0xFFFD) || r >= 0x10000) {
      out.writeCharCode(r);
    }
  }
  return out.toString();
}

String _lines(String text) =>
    text.split('\n').map((l) => _x(l.trim())).where((l) => l.isNotEmpty).join('<br/>');

String _head(String title, String language) => '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<!DOCTYPE html>\n'
    '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" '
    'lang="${_x(language)}" xml:lang="${_x(language)}">\n'
    '<head>\n<meta charset="UTF-8"/>\n<title>$title</title>\n'
    '<link rel="stylesheet" type="text/css" href="../style.css"/>\n'
    '</head>\n<body>\n';

const _container = '<?xml version="1.0" encoding="UTF-8"?>\n'
    '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">\n'
    '<rootfiles>\n<rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>\n'
    '</rootfiles>\n</container>\n';

const _style = 'body { margin: 0 5%; line-height: 1.6; }\n'
    'h1 { font-size: 1.4em; margin: 1.5em 0 1em; }\n'
    'h2 { font-size: 1.15em; }\n'
    'p { margin: 0 0 0.8em; }\n'
    'blockquote { margin: 0 0 0.8em 1.5em; }\n'
    'p.note, p.caption, figcaption { font-size: 0.85em; }\n'
    'pre { white-space: pre-wrap; }\n'
    'figure { margin: 1.2em 0; text-align: center; }\n'
    'img { max-width: 100%; height: auto; }\n';

String _nav(String title, String language, List<({String title, String href})> pages) {
  final out = StringBuffer()..write(_head(_x(title), language));
  out.write('<nav epub:type="toc" id="toc">\n<h1>目录</h1>\n<ol>\n');
  for (final p in pages) {
    out.write('<li><a href="${p.href}">${_x(p.title)}</a></li>\n');
  }
  out.write('</ol>\n</nav>\n</body>\n</html>\n');
  return out.toString();
}

String _ncx(String identifier, String title, List<({String title, String href})> pages) {
  final out = StringBuffer()
    ..write('<?xml version="1.0" encoding="UTF-8"?>\n'
        '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">\n'
        '<head>\n<meta name="dtb:uid" content="${_x(identifier)}"/>\n</head>\n'
        '<docTitle><text>${_x(title)}</text></docTitle>\n<navMap>\n');
  for (var i = 0; i < pages.length; i++) {
    out.write('<navPoint id="n${i + 1}" playOrder="${i + 1}"><navLabel><text>${_x(pages[i].title)}</text></navLabel>'
        '<content src="${pages[i].href}"/></navPoint>\n');
  }
  out.write('</navMap>\n</ncx>\n');
  return out.toString();
}

String _opf({
  required String identifier,
  required String title,
  required List<String> authors,
  required String language,
  required String? publisher,
  required String? description,
  required DateTime modified,
  required List<({String title, String href})> pages,
  required List<({String id, String href, String type})> images,
  required String? cover,
}) {
  final t = modified.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  final when = '${t.year}-${two(t.month)}-${two(t.day)}T${two(t.hour)}:${two(t.minute)}:${two(t.second)}Z';
  final out = StringBuffer()
    ..write('<?xml version="1.0" encoding="UTF-8"?>\n'
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id" '
        'xml:lang="${_x(language)}">\n'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">\n'
        '<dc:identifier id="book-id">${_x(identifier)}</dc:identifier>\n'
        '<dc:title>${_x(title)}</dc:title>\n'
        '<dc:language>${_x(language)}</dc:language>\n');
  for (final a in authors) {
    if (a.trim().isNotEmpty) out.write('<dc:creator>${_x(a.trim())}</dc:creator>\n');
  }
  if (publisher case final p? when p.trim().isNotEmpty) out.write('<dc:publisher>${_x(p.trim())}</dc:publisher>\n');
  if (description case final d? when d.trim().isNotEmpty) out.write('<dc:description>${_x(d.trim())}</dc:description>\n');
  out.write('<meta property="dcterms:modified">$when</meta>\n');
  if (cover != null) out.write('<meta name="cover" content="cover-image"/>\n');
  out.write('</metadata>\n<manifest>\n'
      '<item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>\n'
      '<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>\n'
      '<item id="style" href="style.css" media-type="text/css"/>\n');
  if (cover != null) {
    out.write('<item id="cover-image" href="$cover" media-type="${_imageTypeOfHref(cover)}" properties="cover-image"/>\n');
  }
  for (final i in images) {
    out.write('<item id="${i.id}" href="${i.href}" media-type="${i.type}"/>\n');
  }
  for (var i = 0; i < pages.length; i++) {
    out.write('<item id="s${i + 1}" href="${pages[i].href}" media-type="application/xhtml+xml"/>\n');
  }
  out.write('</manifest>\n<spine toc="ncx">\n');
  for (var i = 0; i < pages.length; i++) {
    out.write('<itemref idref="s${i + 1}"/>\n');
  }
  out.write('</spine>\n</package>\n');
  return out.toString();
}

String? _imageExt(List<int> bytes) {
  bool at(int offset, List<int> magic) {
    if (bytes.length < offset + magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (bytes[offset + i] != magic[i]) return false;
    }
    return true;
  }

  if (at(0, const [0xFF, 0xD8, 0xFF])) return '.jpg';
  if (at(0, const [0x89, 0x50, 0x4E, 0x47])) return '.png';
  if (at(0, ascii.encode('GIF87a')) || at(0, ascii.encode('GIF89a'))) return '.gif';
  if (at(0, ascii.encode('RIFF')) && at(8, ascii.encode('WEBP'))) return '.webp';
  return null;
}

String _imageType(String ext) => switch (ext) {
      '.png' => 'image/png',
      '.webp' => 'image/webp',
      '.gif' => 'image/gif',
      _ => 'image/jpeg',
    };

String _imageTypeOfHref(String href) => _imageType(href.substring(href.lastIndexOf('.')));
