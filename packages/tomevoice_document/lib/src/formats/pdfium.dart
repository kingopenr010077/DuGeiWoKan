// PDFium, called from Dart through its C API.
//
// The second PDF reader. PDFBox (PdfText.kt) reads a PDF in Java and hands
// the words to `pdf.dart` as text, line places and word boxes; this reads the
// same from PDFium's own text page through dart:ffi, so both feed the one
// layout analysis. None of PDFium is wrapped in Kotlin: the same Dart code
// runs on the phone (`libpdfium.so` in the APK) and on a desktop (the same
// library, for the tests).
//
// A page comes out as:
//  * `pages[i]`: the page's lines, `\n` between them and U+2029 at the start
//    of each paragraph, as `bookFromPdfText` takes them;
//  * `layout[i]`: five numbers per line — x, baseline y from the top, width,
//    font size in tenths of a point, and the line's length in UTF-16 units;
//  * `runs[i]`: a count, then four numbers per word (start, length, x, width);
//  * `raised[i]`: three numbers per run set smaller and raised (a note's mark);
//  * `images`: the pictures kept, where they sit and the file each was
//    written to (the same maps `PdfImages.kt` makes);
//  * `bookmarks`, `title` and `author` from the document's own information.

import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// The PDFium library could not be loaded: this build has no second PDF
/// engine (or a desktop test did not set TV_PDFIUM_LIB).
class PdfiumUnavailable implements Exception {
  PdfiumUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A bookmark as PDFium lists it: every level, in document order, with its
/// depth (0 at the top). The page is -1 when it points nowhere.
typedef PdfiumBookmark = ({String title, int page, int level});

/// What PDFium read from a PDF, in the shape `bookFromPdfText` takes.
class PdfiumExtraction {
  const PdfiumExtraction({
    required this.pages,
    required this.layout,
    required this.runs,
    required this.raised,
    required this.images,
    required this.bookmarks,
    this.title,
    this.author,
  });

  final List<String> pages;
  final List<List<int>> layout;
  final List<List<int>> runs;
  final List<List<int>> raised;

  /// The pictures kept: maps of page, x, y, w, h, file, px, py and cover, as
  /// `PdfImages.kt` writes them.
  final List<Map<String, Object?>> images;

  final List<PdfiumBookmark> bookmarks;
  final String? title;
  final String? author;

  int get pageCount => pages.length;
}

/// What PDFium read, in the shape the platform's PDF extraction has (see
/// PdfText.kt, PdfImages.kt): one map, ready to be written to JSON and handed
/// to `bookFromPdfText` through the helpers in formats/pdf.dart.
Map<String, Object?> pdfiumPlatformJson(PdfiumExtraction out) => {
      'text': out.pages.join('\f'),
      'pages': out.pageCount,
      'layout': out.layout,
      'runs': out.runs,
      'raised': out.raised,
      'images': out.images,
      'outline': [
        for (final b in out.bookmarks) {'title': b.title, 'page': b.page, 'level': b.level},
      ],
      'title': out.title,
      'author': out.author,
    };

/// Whether a PDFium library can be loaded here. False on a build that ships
/// none, so the caller can fall back to PDFBox.
bool get pdfiumAvailable {
  try {
    _Pdfium.instance;
    return true;
  } on PdfiumUnavailable {
    return false;
  }
}

/// Reads [path] with PDFium, writing the pictures it keeps into [imagesDir]
/// (when given) as `1.jpg`, `2.png` and so on. Synchronous and CPU-bound: run
/// it in an isolate.
///
/// [onProgress] is told each page done, when given.
PdfiumExtraction extractPdfium(
  String path, {
  String? imagesDir,
  void Function(int done, int total)? onProgress,
}) {
  final pdfium = _Pdfium.instance;
  final bytes = File(path).readAsBytesSync();
  final data = malloc<Uint8>(math.max(bytes.length, 1));
  data.asTypedList(bytes.length).setAll(0, bytes);
  final doc = pdfium.loadMemDocument(data, bytes.length, nullptr);
  if (doc == nullptr) {
    final code = pdfium.getLastError();
    malloc.free(data);
    throw FormatException('PDFium could not open ${path.split('/').last} (error $code).');
  }
  try {
    final count = pdfium.getPageCount(doc);
    if (count <= 0) {
      throw const FormatException('PDFium found no page in this PDF.');
    }
    final pages = <String>[];
    final layout = <List<int>>[];
    final runs = <List<int>>[];
    final raised = <List<int>>[];
    final pictures = <_Picture>[];
    final figures = <_Figure>[];
    for (var i = 0; i < count; i++) {
      final page = pdfium.loadPage(doc, i);
      try {
        final read = _readPage(pdfium, page, i);
        pages.add(read.text);
        layout.add(read.layout);
        runs.add(read.runs);
        raised.add(read.raised);
        pictures.addAll(read.pictures);
        figures.addAll(read.figures);
      } finally {
        pdfium.closePage(page);
      }
      onProgress?.call(i + 1, count);
    }
    final images = _keepImages(pdfium, doc, pictures, figures, imagesDir);
    return PdfiumExtraction(
      pages: pages,
      layout: layout,
      runs: runs,
      raised: raised,
      images: images,
      bookmarks: _bookmarks(pdfium, doc),
      title: _meta(pdfium, doc, 'Title'),
      author: _meta(pdfium, doc, 'Author'),
    );
  } finally {
    pdfium.closeDocument(doc);
    malloc.free(data);
  }
}

/// The drawings on [path]'s pages, written into [dir] as `from + 1`.png and
/// on: for a book whose words and pictures came from PDFBox, which cannot cut
/// a drawing out of the page it was drawn on. [taken] are the pictures the
/// book already has, by page and top-down box: a drawing under one of them
/// would only repeat it. Synchronous and CPU-bound: run it in an isolate.
List<Map<String, Object?>> extractPdfiumFigures(
  String path, {
  required String dir,
  int from = 0,
  List<(int, double, double, double, double)> taken = const [],
  void Function(int done, int total)? onProgress,
}) {
  final pdfium = _Pdfium.instance;
  final bytes = File(path).readAsBytesSync();
  final data = malloc<Uint8>(math.max(bytes.length, 1));
  data.asTypedList(bytes.length).setAll(0, bytes);
  final doc = pdfium.loadMemDocument(data, bytes.length, nullptr);
  if (doc == nullptr) {
    final code = pdfium.getLastError();
    malloc.free(data);
    throw FormatException('PDFium could not open ${path.split('/').last} (error $code).');
  }
  try {
    final count = pdfium.getPageCount(doc);
    final figures = <_Figure>[];
    for (var i = 0; i < count; i++) {
      final page = pdfium.loadPage(doc, i);
      if (page == nullptr) continue;
      try {
        figures.addAll(_readPage(pdfium, page, i).figures);
      } finally {
        pdfium.closePage(page);
      }
      onProgress?.call(i + 1, count);
    }
    if (figures.isEmpty) return const [];
    Directory(dir).createSync(recursive: true);
    return _saveFigures(
      pdfium,
      doc,
      _onceFigures(pdfium, doc, figures),
      [for (final t in taken) _Picture(t.$1, 0, t.$2, t.$3, t.$4, t.$5, 0)],
      dir,
      from,
    );
  } finally {
    pdfium.closeDocument(doc);
    malloc.free(data);
  }
}

/// A picture found on a page, before the decoration is sorted out.
class _Picture {
  _Picture(this.page, this.index, this.x, this.y, this.w, this.h, this.filterCount);

  final int page;

  /// The picture's place among its page's objects: the page is loaded again
  /// to write the picture, by which time the handle is closed.
  final int index;
  final double x;
  final double y;
  final double w;
  final double h;

  /// How many filters the picture's stored bytes go through; one DCTDecode
  /// means the bytes are a JPEG and can be kept as they are.
  final int filterCount;
}

/// A small number printed at a diagram's edge, joined by a leader line to a
/// part it names in the legend below ("1", "14"). It is part of the picture:
/// without it the reader cannot tell which line names which part.
typedef _Label = ({double x, double y, double w, double h, String text});

/// A drawing on a page — a diagram, a screenshot drawn in vectors — kept as
/// a picture cut from the page's own rendering.
class _Figure {
  _Figure(this.page, this.x, this.y, this.w, this.h, this.words, this.labels);

  final int page;
  final double x;
  final double y;
  final double w;
  final double h;

  /// The page's lines, top-down: a block often holds the words around the
  /// picture too (its caption, the paragraph its band crosses), which are
  /// wiped out of the cut so that the picture alone is shown.
  final List<(double, double, double, double)> words;

  /// Legend numbers printed just outside the drawing, kept in the cut.
  final List<_Label> labels;
}

/// Finds the small numbers set beside diagrams. A legend number is one or two
/// digits in small type; a page number is in small type too, but sits far from
/// any drawing and is weeded out when a block claims its nearby labels.
///
/// Digits are read from the glyphs, not the lines: "9 12" on one baseline is
/// two labels at two places, not one long word spanning both diagrams.
List<_Label> _figureLabels(List<_LineOf> lines) {
  final out = <_Label>[];
  for (final line in lines) {
    final size = line.size;
    // Labels are set much smaller than body text; a caption or a heading is
    // not a label even if it happens to be only a number.
    if (size <= 0 || size > 9.5) continue;
    final glyphs = [...line.glyphs]..sort((a, b) => a.left.compareTo(b.left));
    var i = 0;
    while (i < glyphs.length) {
      final g = glyphs[i];
      if (g.code < 0x30 || g.code > 0x39) {
        i++;
        continue;
      }
      var j = i + 1;
      var text = String.fromCharCode(g.code);
      var right = g.right;
      // Adjacent digits make one number; a gap makes the next label.
      while (j < glyphs.length) {
        final h = glyphs[j];
        if (h.code < 0x30 || h.code > 0x39 || h.left - right > 1.5) break;
        text += String.fromCharCode(h.code);
        right = h.right;
        j++;
      }
      if (text.length <= 2) {
        out.add((
          x: g.left,
          y: line.base - size * 0.85,
          w: right - g.left,
          h: size * 1.05,
          text: text,
        ));
      }
      i = j > i ? j : i + 1;
    }
  }
  return out;
}

/// One page read: its text and where everything sits.
class _PageRead {
  _PageRead(this.text, this.layout, this.runs, this.raised, this.pictures, this.figures);

  final String text;
  final List<int> layout;
  final List<int> runs;
  final List<int> raised;
  final List<_Picture> pictures;
  final List<_Figure> figures;
}

/// A character on a page, placed in top-down points.
class _Glyph {
  _Glyph(this.code, this.left, this.right, this.base, this.size, this.order, this.boxHeight,
      this.spaceBefore);

  final int code;

  /// Whether PDFium's text page has a space just before it.
  ///
  /// A space is no glyph: it has no ink to place, and PDFium puts the one it
  /// generates where the pen was when it saw a gap, which is often inside the
  /// letter before ("PD F" for a tracked-out "PDF"). So a space is kept as
  /// a mark on the next character and made a space only if the gap there is
  /// wide enough to be one.
  final bool spaceBefore;
  final double left;
  final double right;

  /// The glyph's box height, which says its size when PDFium's own does not.
  final double boxHeight;

  /// The baseline, from the page's top.
  final double base;
  final double size;

  /// Its place in the content stream, to read right-to-left text as drawn.
  final int order;

  /// Where its text starts in the line, and how long it is in UTF-16 units.
  int textIndex = -1;
  int textLength = 1;
}

/// A line of a page as it is built up.
class _LineOf {
  final List<_Glyph> glyphs = [];
  double base = 0;

  /// The size most of its glyphs are set in, in points.
  double size = 0;

  /// Where the line begins, and how far it reaches.
  double get left {
    var x = double.infinity;
    for (final g in glyphs) {
      if (g.left < x) x = g.left;
    }
    return x.isFinite ? x : 0;
  }

  double get right {
    var x = -double.infinity;
    for (final g in glyphs) {
      if (g.right > x) x = g.right;
    }
    return x.isFinite ? x : 0;
  }
}

bool _isSpace(int code) => code == 0x20 || code == 0x09 || code == 0xA0 || code == 0x3000;

/// Whether a character is set in a script whose glyphs fill the em: a CJK
/// character's width is its font size, which is how its size is found when
/// the PDF says only "1" (a text matrix scaled). See [_sizeOf].
bool _fullWidth(int code) =>
    (code >= 0x2E80 && code <= 0x9FFF) ||
    (code >= 0xAC00 && code <= 0xD7AF) ||
    (code >= 0xF900 && code <= 0xFAFF) ||
    (code >= 0xFF00 && code <= 0xFFEF) ||
    (code >= 0x3000 && code <= 0x303F);

/// A comma, a bracket, a dash: a glyph whose ink sits in part of its cell, so
/// the space after it is the cell's, not a word space.
bool _isPunctuation(int code) =>
    (code >= 0x3000 && code <= 0x303F) || // CJK punctuation
    (code >= 0xFF01 && code <= 0xFF20) || // full-width forms
    (code >= 0xFF3B && code <= 0xFF40) ||
    (code >= 0xFF5B && code <= 0xFF65) ||
    (code >= 0x2000 && code <= 0x206F) || // general punctuation, dashes
    (code >= 0x21 && code <= 0x2F) ||
    (code >= 0x3A && code <= 0x40) ||
    (code >= 0x5B && code <= 0x60) ||
    (code >= 0x7B && code <= 0x7E);

/// A line break or a page break PDFium generated: it ends a line, and is
/// never a glyph of its own (lines are found by place).
bool _isBreak(int code) => code == 0x0A || code == 0x0D || code == 0x0C;

_PageRead _readPage(_Pdfium p, Pointer<Void> page, int pageIndex) {
  final geom = _Geometry(p, page);
  final textPage = p.textLoadPage(page);
  try {
    final count = p.textCountChars(textPage);
    final glyphs = <_Glyph>[];
    var spaceBefore = false;
    for (var i = 0; i < count; i++) {
      final code = p.textUnicode(textPage, i);
      if (code == 0 || code == 0xFEFF || code == 0xFFFE || code == 0xFFFF) continue;
      if (_isBreak(code)) {
        spaceBefore = false;
        continue;
      }
      if (_isSpace(code)) {
        spaceBefore = true;
        continue;
      }
      if (!p.textCharBox(textPage, i)) continue;
      final size = p.textFontSize(textPage, i);
      final x1 = geom.x(p.boxLeft, p.boxBottom);
      final x2 = geom.x(p.boxRight, p.boxTop);
      final y1 = geom.y(p.boxLeft, p.boxBottom);
      final y2 = geom.y(p.boxRight, p.boxTop);
      if (!p.textCharOrigin(textPage, i)) continue;
      final base = geom.y(p.originX, p.originY);
      final left = math.min(x1, x2), right = math.max(x1, x2);
      if (right - left < 0.01 && !_isSpace(code)) {
        // A glyph with no width of its own (a mark drawn on the one before):
        // no text of its own to read, and no box to lay out.
        continue;
      }
      glyphs.add(_Glyph(code, left, right, base, size > 0 ? size : 0, i,
          (y1 - y2).abs(), spaceBefore));
      spaceBefore = false;
    }
    final lines = _lines(glyphs);
    final text = StringBuffer();
    final layout = <int>[];
    final runs = <int>[];
    final raised = <int>[];
    final pictures = <_Picture>[];
    final figures = <_Figure>[];
    final table = _writePage(text, layout, runs, raised, lines);
    _readPictures(p, page, geom, pageIndex, pictures);
    // The words, so a drawing that is only a table's rules or a paragraph's
    // underline is told from one that is a picture.
    final words = <(double, double, double, double)>[
      for (final line in lines)
        if (line.glyphs.isNotEmpty)
          (
            line.left,
            line.base - line.size * 0.85,
            line.right - line.left,
            line.size * 1.05,
          ),
    ];
    // Legend numbers beside a diagram: they are read from the text like any
    // other words, but must also stay in the picture, so the lines pointing
    // at the device still say which part they mean.
    final labels = _figureLabels(lines);
    // A table's rules are drawn as paths, and would be cut out as a picture
    // of the table beside the table the words make.
    if (!table) _readFigures(p, page, geom, pageIndex, figures, words, labels);
    return _PageRead(text.toString(), layout, runs, raised, pictures, figures);
  } finally {
    p.textClosePage(textPage);
  }
}

/// The page's glyphs grouped into lines: a line is a run of glyphs set on one
/// baseline, two columns of a page drawn line by line included.
List<_LineOf> _lines(List<_Glyph> glyphs) {
  if (glyphs.isEmpty) return const [];
  final sorted = [...glyphs]..sort((a, b) {
      final d = a.base.compareTo(b.base);
      return d != 0 ? d : a.left.compareTo(b.left);
    });
  final lines = <_LineOf>[];
  for (final g in sorted) {
    _LineOf? best;
    var bestDistance = double.infinity;
    // The lines nearest in place: glyphs are sorted by baseline, so the last
    // few lines hold the one this glyph belongs to (a superscript sits a
    // third of an em up).
    for (var i = lines.length - 1; i >= 0 && i >= lines.length - 8; i--) {
      final line = lines[i];
      final em = math.max(line.size, g.size);
      final tolerance = 0.45 * (em > 0 ? em : 10);
      final d = (g.base - line.base).abs();
      if (d <= tolerance && d < bestDistance) {
        bestDistance = d;
        best = line;
        break;
      }
    }
    if (best == null) {
      lines.add(_LineOf()
        ..base = g.base
        ..glyphs.add(g));
    } else {
      best.glyphs.add(g);
    }
  }
  for (final line in lines) {
    line.base = _median([for (final g in line.glyphs) if (g.size > 0) g.base]);
    line.size = _sizeOf(line.glyphs);
  }
  lines.sort((a, b) {
    final d = a.base.compareTo(b.base);
    return d != 0 ? d : a.left.compareTo(b.left);
  });
  return lines;
}

double _median(List<double> values) {
  if (values.isEmpty) return 0;
  final sorted = [...values]..sort();
  return sorted[sorted.length ~/ 2];
}

/// The size the line is set in, in points.
///
/// Usually PDFium says so. Some PDFs (a text matrix scaled over a font of
/// size 1) have it say 1 for every glyph; the glyphs then tell it: a CJK
/// character fills the em, so its width is the size, and a Latin one reaches
/// about seven tenths of it.
double _sizeOf(List<_Glyph> glyphs) {
  final reported = _dominantSize(glyphs);
  if (reported > 1.5) return reported;
  final wide = [
    for (final g in glyphs)
      if (g.size <= 1.5 && _fullWidth(g.code) && g.right - g.left > 0) g.right - g.left,
  ];
  if (wide.length >= 2) return _median(wide);
  final tall = [
    for (final g in glyphs)
      if (g.size <= 1.5 && !_isSpace(g.code) && g.boxHeight > 0) g.boxHeight,
  ];
  if (tall.isNotEmpty) return _median(tall) / 0.72;
  return reported > 0 ? reported : 10;
}

/// The size most of the line's glyphs are said to be set in, in points (a
/// note's mark does not make a line small).
double _dominantSize(List<_Glyph> glyphs) {
  final counts = <int, int>{};
  final sizes = <int, double>{};
  for (final g in glyphs) {
    if (g.size <= 0) continue;
    final k = (g.size * 10).round();
    counts[k] = (counts[k] ?? 0) + 1;
    sizes[k] = g.size;
  }
  var best = 0, most = 0;
  counts.forEach((k, n) {
    if (n > most) {
      most = n;
      best = k;
    }
  });
  return sizes[best] ?? 0;
}

/// The line's glyphs in reading order: left to right, or as drawn when the
/// line is right-to-left (Hebrew, Arabic), whose glyphs come decreasing.
List<_Glyph> _readingOrder(_LineOf line) {
  final glyphs = [...line.glyphs];
  var decreasing = 0, pairs = 0;
  for (var i = 1; i < glyphs.length; i++) {
    pairs++;
    if (glyphs[i].left < glyphs[i - 1].left - 0.01) decreasing++;
  }
  final rtl = glyphs.any((g) => g.code >= 0x0590 && g.code <= 0x08FF);
  if (rtl && pairs > 0 && decreasing * 10 > pairs * 7) return glyphs;
  glyphs.sort((a, b) => a.left.compareTo(b.left));
  return glyphs;
}

/// A line built into the text it says and the places of its words.
class _Built {
  const _Built(this.text, this.runs, this.marks, this.x, this.w, this.base, this.size);

  final String text;

  /// Where each of its words sits: start in [text], length, x and width.
  final List<(int, int, double, double)> runs;

  /// The runs set smaller and raised (a note's mark): start and length.
  final List<(int, int)> marks;

  final double x;
  final double w;
  final double base;
  final double size;

  double get right => x + w;
}

/// Builds a line's text: its words, the spaces of the page, and the marks.
///
/// With [from] and [to] it builds the part of the line between those glyphs,
/// which is how a line drawn across two columns becomes two.
_Built _buildLine(_LineOf line, List<_Glyph> glyphs, [int from = 0, int? to]) {
  final end = to ?? glyphs.length;
  final em = line.size > 0 ? line.size : 10.0;
  final body = StringBuffer();
  final lineRuns = <(int, int, double, double)>[];
  final marks = <(int, int)>[];
  int? start;
  var runLeft = 0.0, runRight = 0.0;
  var lastRight = double.nan;
  var lastCode = -1;
  var raisedAt = -1, raisedEnd = -1;

  void endRun() {
    if (start != null) {
      lineRuns.add((start!, body.length - start!, runLeft, runRight - runLeft));
      start = null;
    }
  }

  for (var k = from; k < end; k++) {
    final g = glyphs[k];
    if (body.isNotEmpty && lastCode != 0x20) {
      final gap = lastRight.isNaN ? 0.0 : g.left - lastRight;
      if (gap >= 0.8 * em) {
        // A gap wide enough to be a column's gutter, or the stretch inside a
        // title: two words either side of it.
        if (!_isPunctuation(lastCode) && !_isPunctuation(g.code)) {
          body.write(' ');
          lastCode = 0x20;
        }
        endRun();
      } else if (g.spaceBefore && gap >= 0.22 * em) {
        // PDFium saw a space here, and the letters are apart enough for one:
        // a word gap. A tracked-out word's letters are nearer than that, and
        // stay one word.
        body.write(' ');
        lastCode = 0x20;
        endRun();
      }
    }
    g.textIndex = body.length;
    var length = 1;
    body.writeCharCode(g.code);
    // A character outside the BMP comes as two UTF-16 units: the low half
    // follows in place, and is no glyph of its own.
    if (g.code >= 0xD800 &&
        g.code <= 0xDBFF &&
        k + 1 < end &&
        glyphs[k + 1].code >= 0xDC00 &&
        glyphs[k + 1].code <= 0xDFFF) {
      body.writeCharCode(glyphs[++k].code);
      length = 2;
    }
    g.textLength = length;
    if (start == null) {
      start = g.textIndex;
      runLeft = g.left;
      runRight = g.right;
    } else {
      runLeft = math.min(runLeft, g.left);
      runRight = math.max(runRight, g.right);
    }
    lastRight = g.right;
    lastCode = g.code;
    // A run set much smaller than the line and raised above it: a note's
    // mark ("Michaelmas,¹"), which the reader shows and does not say.
    final isRaised = line.size > 0 &&
        g.size > 0 &&
        g.size * 1.25 <= line.size &&
        g.base < line.base - line.size / 6;
    if (isRaised) {
      if (raisedAt < 0) {
        raisedAt = g.textIndex;
        raisedEnd = g.textIndex + length;
      } else if (g.textIndex == raisedEnd) {
        raisedEnd = g.textIndex + length;
      } else {
        marks.add((raisedAt, raisedEnd - raisedAt));
        raisedAt = g.textIndex;
        raisedEnd = g.textIndex + length;
      }
    } else if (raisedAt >= 0) {
      marks.add((raisedAt, raisedEnd - raisedAt));
      raisedAt = -1;
    }
  }
  if (raisedAt >= 0) marks.add((raisedAt, raisedEnd - raisedAt));
  endRun();
  // Trailing spaces are no part of a line, and neither is the ragged edge
  // of the page's right margin.
  final whole = body.toString();
  var textEnd = whole.length;
  while (textEnd > 0 && whole.codeUnitAt(textEnd - 1) == 0x20) {
    textEnd--;
  }
  final text = whole.substring(0, textEnd);
  var x = double.infinity, right = 0.0, widest = 0.0;
  for (final g in glyphs.skip(from).take(end - from)) {
    if (g.textIndex >= end) break;
    if (g.left < x) x = g.left;
    if (g.right > right) right = g.right;
    if (g.size > widest) widest = g.size;
  }
  if (!x.isFinite) x = line.left;
  final size = line.size > 0 ? line.size : (widest > 0 ? widest : 10.0);
  final runs = [
    for (final r in lineRuns)
      if (r.$1 < textEnd) (r.$1, math.min(r.$2, textEnd - r.$1), r.$3, r.$4),
  ];
  return _Built(text, runs, marks, x, math.max(0, right - x), line.base, size);
}

/// The page's lines in reading order, and whether it is set in columns.
///
/// A page whose lines hold a gutter down it was drawn line by line across
/// two columns; a reader goes down one column and then down the other, and
/// this cuts each line at the gutter and puts the halves in that order. A
/// page drawn column by column already reads in order.
bool _writePage(
  StringBuffer text,
  List<int> layout,
  List<int> runs,
  List<int> raised,
  List<_LineOf> lines,
) {
  final glyphLines = [for (final line in lines) _readingOrder(line)];
  final built = [
    for (var i = 0; i < lines.length; i++) _buildLine(lines[i], glyphLines[i]),
  ];
  final wallTable = _tableLike(built);
  final gutter = wallTable ? null : _gutterOf(lines, built, glyphLines);
  final parts = <List<_Built>>[
    for (var i = 0; i < lines.length; i++) _partsOf(lines[i], glyphLines[i], built[i], gutter),
  ];
  final all = [for (final p in parts) ...p];
  final fullEdge = _edgeOf([for (final p in parts) if (p.length == 1) p[0]]);

  // The page's top and bottom lines — a running head, a page number, a rule
  // at the foot — are furniture, not the text's margin: a page number sat
  // between the columns and made every line of the right-hand one look set
  // in, so each of its lines started a paragraph.
  var top = double.infinity, bottom = -double.infinity;
  for (final p in all) {
    if (p.base < top) top = p.base;
    if (p.base > bottom) bottom = p.base;
  }
  bool furniture(_Built p) {
    final em = p.size > 0 ? p.size : 10.0;
    return p.base < top + 1.5 * em || p.base > bottom - 1.5 * em;
  }

  /// The left edge [part] is set against: the nearest line that starts
  /// further left, within a few ems (a cover's centred lines are not set in
  /// from the margin at the foot of the page). Only body lines of [part]'s
  /// own column count.
  double leftOf(_Built part, [Iterable<_Built>? among]) {
    final em = part.size > 0 ? part.size : 10.0;
    var margin = part.x;
    for (final other in among ?? all) {
      if (furniture(other)) continue;
      if (other.x < margin && part.x - other.x <= 6 * em) margin = other.x;
    }
    return margin;
  }

  _Built? previous;
  double? previousEdge;
  var written = 0;

  void write(_Built part, {required bool mark, required double edge}) {
    if (mark) text.write('\u2029');
    text.write(part.text);
    text.write('\n');
    layout
      ..add(part.x.round())
      ..add(part.base.round())
      ..add(math.max(0, part.w.round()))
      ..add((part.size * 10).round())
      ..add(part.text.length);
    runs.add(part.runs.length);
    for (final r in part.runs) {
      runs
        ..add(r.$1)
        ..add(r.$2)
        ..add(r.$3.round())
        ..add(math.max(1, r.$4.round()));
    }
    for (final m in part.marks) {
      raised.addAll([written, m.$1, m.$2]);
    }
    written++;
    previous = part;
    previousEdge = edge;
  }

  /// Whether [part] starts a paragraph after [before], by its place: in
  /// another size, after a wider gap than a line, set in from its column's
  /// edge, or after a line that stopped short of it. A page's foot line
  /// ([pageFoot]) is never given a paragraph mark: a page number set between
  /// the columns would end the paragraph that runs from one to the next, and
  /// the mark stayed after the number was taken out.
  bool starts(_Built part, double left, double edge,
      {bool shortEnds = false, bool pageFoot = false}) {
    final before = previous;
    if (before == null) return true;
    final em = part.size > 0 ? part.size : 10.0;
    final beforeEm = before.size > 0 ? before.size : 10.0;
    if (part.size > 0 &&
        before.size > 0 &&
        (part.size >= before.size * 1.1 || before.size >= part.size * 1.1)) {
      return true;
    }
    if (!pageFoot && part.base - before.base > 1.75 * beforeEm) return true;
    if (shortEnds && before.right < (previousEdge ?? edge) - 1.5 * beforeEm) return true;
    return part.x - left >= 0.8 * em;
  }

  bool atFoot(_Built part) {
    final em = part.size > 0 ? part.size : 10.0;
    return part.base > bottom - 1.5 * em;
  }

  var i = 0;
  while (i < parts.length) {
    if (parts[i].length == 1) {
      final part = parts[i][0];
      write(part, mark: starts(part, leftOf(part), fullEdge, pageFoot: atFoot(part)), edge: fullEdge);
      i++;
      continue;
    }
    var end = i;
    while (end < parts.length && parts[end].length == 2) {
      end++;
    }
    final lefts = [for (var k = i; k < end; k++) parts[k][0]];
    final rights = [for (var k = i; k < end; k++) parts[k][1]];
    final leftEdge = _edgeOf(lefts), rightEdge = _edgeOf(rights);
    for (final part in lefts) {
      write(part, mark: starts(part, leftOf(part, lefts), leftEdge, shortEnds: true), edge: leftEdge);
    }
    for (var k = 0; k < rights.length; k++) {
      final part = rights[k];
      // A column's first line carries on the last of the column before it:
      // its short line is where the column ends, not where a paragraph does.
      // The reflow still starts a new paragraph there when a sentence ends.
      write(
        part,
        mark: starts(part, leftOf(part, rights), rightEdge, shortEnds: k > 0),
        edge: rightEdge,
      );
    }
    i = end;
  }
  return wallTable;
}

/// The right edge most of [parts] reach: where a justified line ends.
double _edgeOf(List<_Built> parts) {
  if (parts.isEmpty) return 0;
  final ends = [for (final p in parts) p.right]..sort();
  return ends[((ends.length - 1) * 3) ~/ 4];
}

/// [line] cut at [gutter] into the two columns it sets on one baseline, when
/// its glyphs leave a gap there; otherwise the line as it is.
List<_Built> _partsOf(_LineOf line, List<_Glyph> glyphs, _Built built, double? gutter) {
  if (gutter == null || glyphs.length < 2) return [built];
  final em = built.size > 0 ? built.size : 10.0;
  for (var k = 1; k < glyphs.length; k++) {
    final a = glyphs[k - 1], b = glyphs[k];
    if (a.right > gutter + 0.4 * em) continue;
    if (b.left < gutter - 0.4 * em) continue;
    // The gutter was measured from these very boxes, whose CJK cells reach
    // past the ink: a real gutter can read narrower than the em, so only a
    // kern-sized gap is refused here.
    if (b.left - a.right < math.max(0.35 * em, 2.0)) continue;
    final left = _buildLine(line, glyphs, 0, k);
    final right = _buildLine(line, glyphs, k);
    if (left.text.isEmpty || right.text.isEmpty || left.w < 1 || right.w < 1) continue;
    return [left, right];
  }
  return [built];
}

/// Where the page's columns meet: the x of the wide gap most of its lines
/// have, or null when it is set in one column. A gutter takes a gap of 0.8 em
/// or more (a word space is a quarter of one), a third of the lines with
/// words on both sides of it, whose right-hand words start in line — and
/// lines that really do split there.
double? _gutterOf(List<_LineOf> raw, List<_Built> lines, List<List<_Glyph>> glyphs) {
  final seen = <int, Map<int, double>>{};
  var withWords = 0;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.runs.length < 2) continue;
    withWords++;
    final em = line.size > 0 ? line.size : 10.0;
    for (var k = 1; k < line.runs.length; k++) {
      final a = line.runs[k - 1], b = line.runs[k];
      final gap = b.$3 - (a.$3 + a.$4);
      if (gap < em * 0.8) continue;
      final mid = (a.$3 + a.$4 + b.$3) / 2;
      (seen[(mid / 4).round()] ??= <int, double>{})[i] = b.$3;
    }
  }
  if (withWords < 4) return null;
  final need = math.max(3, (withWords * 0.35).ceil());
  int? best;
  var most = 0;
  seen.forEach((bucket, who) {
    if (who.length > most) {
      most = who.length;
      best = bucket;
    }
  });
  final bucket = best;
  if (bucket == null || most < need) return null;
  final starts = seen[bucket]!.values.toList()..sort();
  final median = starts[starts.length ~/ 2];
  final lined = starts.where((x) => (x - median).abs() <= 6).length;
  if (lined * 10 < starts.length * 7) return null;
  final gutter = bucket * 4.0;
  var split = 0;
  for (var i = 0; i < lines.length; i++) {
    if (_partsOf(raw[i], glyphs[i], lines[i], gutter).length == 2) split++;
  }
  if (split < 4 || split * 10 < withWords * 6) return null;
  return gutter;
}

/// Whether the page's lines carry three or more gaps lined up down it, as a
/// table's cells do: cells side by side, not two columns of prose. Cutting a
/// table's rows at their first gap would read its columns one after another.
bool _tableLike(List<_Built> lines) {
  final seen = <int, Set<int>>{};
  var withWords = 0;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.runs.length < 2) continue;
    withWords++;
    final em = line.size > 0 ? line.size : 10.0;
    for (var k = 1; k < line.runs.length; k++) {
      final a = line.runs[k - 1], b = line.runs[k];
      if (b.$3 - (a.$3 + a.$4) < em * 0.8) continue;
      (seen[((a.$3 + a.$4 + b.$3) / 2 / 4).round()] ??= <int>{}).add(i);
    }
  }
  if (withWords < 4) return false;
  var strong = 0;
  for (final who in seen.values) {
    if (who.length * 10 >= withWords * 3) strong++;
  }
  return strong >= 3;
}

/// The page's drawings: the ink of its paths and shadings, gathered into the
/// blocks they make, in top-down points. A drawing is what is left when the
/// words are taken out: a diagram, a screenshot drawn in vectors, a chart's
/// bars. Rules, bullets, a table's grid and a page's background are not.
void _readFigures(
  _Pdfium p,
  Pointer<Void> page,
  _Geometry geom,
  int pageIndex,
  List<_Figure> out,
  List<(double, double, double, double)> words,
  List<_Label> labels,
) {
  final boxes = <(double, double, double, double)>[];

  void walk(Pointer<Void> object, (double, double, double, double, double, double) m, int depth) {
    final type = p.pageObjType(object);
    if (type == 5) {
      // A form's own objects are set in its coordinates: its transform puts
      // them on the page, and a form can hold another.
      if (depth > 6) return;
      final own = p.formMatrix(object);
      final next = own == null ? m : _compose(m, own);
      final count = p.formCountObjects(object);
      for (var i = 0; i < count; i++) {
        final child = p.formGetObject(object, i);
        if (child != nullptr) walk(child, next, depth + 1);
      }
      return;
    }
    if (type != 2 && type != 4) return; // path, shading
    if (!p.pageObjBounds(object)) return;
    var x1 = double.infinity, y1 = double.infinity;
    var x2 = -double.infinity, y2 = -double.infinity;
    for (final (px, py) in [
      (p.boundsLeft, p.boundsBottom),
      (p.boundsLeft, p.boundsTop),
      (p.boundsRight, p.boundsBottom),
      (p.boundsRight, p.boundsTop),
    ]) {
      final (ox, oy) = _apply(m, px, py);
      final x = geom.x(ox, oy), y = geom.y(ox, oy);
      if (x < x1) x1 = x;
      if (x > x2) x2 = x;
      if (y < y1) y1 = y;
      if (y > y2) y2 = y;
    }
    final w = x2 - x1, h = y2 - y1;
    if (w <= 0 || h <= 0) return;
    boxes.add((x1, y1, w, h));
  }

  final count = p.pageCountObjects(page);
  for (var i = 0; i < count; i++) {
    final object = p.pageGetObject(page, i);
    if (object != nullptr) walk(object, (1, 0, 0, 1, 0, 0), 0);
  }
  if (boxes.isEmpty) return;
  out.addAll(_blocksOf(pageIndex, boxes, words, labels, geom.width * geom.height));
}

/// A point through a matrix.
(double, double) _apply((double, double, double, double, double, double) m, double x, double y) =>
    (m.$1 * x + m.$3 * y + m.$5, m.$2 * x + m.$4 * y + m.$6);

/// [inner] then [outer]: a form's transform inside its parent's.
(double, double, double, double, double, double) _compose(
  (double, double, double, double, double, double) outer,
  (double, double, double, double, double, double) inner,
) {
  final (a1, b1, c1, d1, e1, f1) = outer;
  final (a2, b2, c2, d2, e2, f2) = inner;
  return (
    a1 * a2 + c1 * b2,
    b1 * a2 + d1 * b2,
    a1 * c2 + c1 * d2,
    b1 * c2 + d1 * d2,
    a1 * e2 + c1 * f2 + e1,
    b1 * e2 + d1 * f2 + f1,
  );
}

/// The boxes gathered into the blocks a reader would see: the page is cut
/// at its wide gaps, down and then across, and each cell that holds ink is
/// a block. A block the words mostly fill is a table's grid or a paragraph's
/// underline, not a picture.
List<_Figure> _blocksOf(
  int page,
  List<(double, double, double, double)> boxes,
  List<(double, double, double, double)> words,
  List<_Label> labels,
  double pageArea,
) {
  const gap = 8.0;
  final out = <_Figure>[];

  /// [boxes] cut into bands at the gaps down the page, each band a list of
  /// the boxes it holds.
  final spans = [...boxes]..sort((a, b) => a.$2.compareTo(b.$2));
  final bands = <(double, double)>[];
  for (final b in spans) {
    final top = b.$2, bottom = b.$2 + b.$4;
    if (bands.isEmpty || top > bands.last.$2 + gap) {
      bands.add((top, bottom));
    } else if (bottom > bands.last.$2) {
      bands[bands.length - 1] = (bands.last.$1, bottom);
    }
  }

  for (final band in bands) {
    final inside = [
      for (final b in boxes)
        if (b.$2 + b.$4 > band.$1 && b.$2 < band.$2) b,
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    if (inside.isEmpty) continue;
    final columns = <(double, double)>[];
    for (final b in inside) {
      final left = b.$1, right = b.$1 + b.$3;
      if (columns.isEmpty || left > columns.last.$2 + gap) {
        columns.add((left, right));
      } else if (right > columns.last.$2) {
        columns[columns.length - 1] = (columns.last.$1, right);
      }
    }
    for (final column in columns) {
      var top = double.infinity, bottom = -double.infinity;
      for (final b in inside) {
        if (b.$1 >= column.$2 || b.$1 + b.$3 <= column.$1) continue;
        if (b.$2 < top) top = b.$2;
        if (b.$2 + b.$4 > bottom) bottom = b.$2 + b.$4;
      }
      if (!top.isFinite || bottom <= top) continue;
      var box = (column.$1, top, column.$2 - column.$1, bottom - top);

      // Legend numbers belong to the drawing: "1" beside the camera, "15" at
      // its right, and often just inside the drawing's own bounds, where the
      // leader line ends and the digits are set at its tip. They must not be
      // wiped out of the cut or cropped away — without them the leader lines
      // point at nothing and the reader cannot match a part to its name.
      //
      // A label is part of the block when it lies inside it or within
      // [reach] of an edge (a number may sit just outside the vector bounds).
      // A page number, or the legend's own "1." well below, is farther away
      // and claims no block. Digits well inside a drawing are part of it too
      // (the numbers on a dial), so being inside is enough.
      final claimed = <_Label>[];
      final baseLeft = box.$1, baseTop = box.$2;
      final baseRight = box.$1 + box.$3, baseBottom = box.$2 + box.$4;
      var left = baseLeft, right = baseRight;
      var topEdge = baseTop, bottomEdge = baseBottom;
      // A leader line is short: a number farther than this from the drawing
      // is not a callout of it.
      const reach = 16.0;
      for (final label in labels) {
        final l = label.x, r = label.x + label.w;
        final t = label.y, b = label.y + label.h;
        final dx = math.max(0.0, math.max(baseLeft - r, l - baseRight));
        final dy = math.max(0.0, math.max(baseTop - b, t - baseBottom));
        if (dx > reach || dy > reach) continue;
        claimed.add(label);
        if (l < left) left = l;
        if (r > right) right = r;
        if (t < topEdge) topEdge = t;
        if (b > bottomEdge) bottomEdge = b;
      }
      box = (left, topEdge, right - left, bottomEdge - topEdge);

      if (box.$3 < 24 || box.$4 < 24) continue;
      final area = box.$3 * box.$4;
      if (area < pageArea * 0.006 || area > pageArea * 0.85) continue;
      // A rule, a band, a frame: long and thin, not a picture.
      final long = math.max(box.$3, box.$4), short = math.min(box.$3, box.$4);
      if (long > short * 6 && short < 40) continue;
      var covered = 0.0;
      for (final w in words) {
        // Legend numbers are part of the picture, not text laid over it.
        final isLabel = claimed.any((l) =>
            w.$2 <= l.y + l.h && w.$2 + w.$4 >= l.y &&
            w.$1 <= l.x + l.w && w.$1 + w.$3 >= l.x);
        if (!isLabel) covered += _intersection(box, w);
      }
      if (covered > area * 0.4) continue;
      out.add(_Figure(page, box.$1, box.$2, box.$3, box.$4, words, claimed));
    }
  }
  out.sort((a, b) {
    final byY = a.y.compareTo(b.y);
    return byY != 0 ? byY : a.x.compareTo(b.x);
  });
  return out;
}

/// How much of two boxes overlaps, in square points.
double _intersection(
  (double, double, double, double) a,
  (double, double, double, double) b,
) {
  final left = math.max(a.$1, b.$1), top = math.max(a.$2, b.$2);
  final right = math.min(a.$1 + a.$3, b.$1 + b.$3);
  final bottom = math.min(a.$2 + a.$4, b.$2 + b.$4);
  if (right <= left || bottom <= top) return 0;
  return (right - left) * (bottom - top);
}

/// How much of [figure] the bitmaps on its page already show.
double _picturesCover(_Figure figure, List<_Picture> pictures) {
  final area = figure.w * figure.h;
  if (area <= 0) return 0;
  var covered = 0.0;
  for (final picture in pictures) {
    if (picture.page != figure.page) continue;
    covered += _intersection(
      (picture.x, picture.y, picture.w, picture.h),
      (figure.x, figure.y, figure.w, figure.h),
    );
  }
  return math.min(1.0, covered / area);
}

/// The drawings drawn on no more than a few pages: one at the same place on
/// page after page is a header's band or a logo.
List<_Figure> _onceFigures(_Pdfium p, Pointer<Void> doc, List<_Figure> figures) {
  final places = <String, Set<int>>{};
  for (final f in figures) {
    (places[_figurePlace(f)] ??= <int>{}).add(f.page);
  }
  final repeats = math.max(3, (p.getPageCount(doc) * 35) ~/ 100);
  return [
    for (final f in figures)
      if ((places[_figurePlace(f)]?.length ?? 0) < repeats) f,
  ];
}

/// A drawing's place, rounded to four points: the same band on many pages
/// shares it.
String _figurePlace(_Figure f) =>
    '${(f.x / 4).round()}:${(f.y / 4).round()}:${(f.w / 4).round()}:${(f.h / 4).round()}';

/// Writes the drawings as pictures, each cut from its page's own rendering:
/// the page is drawn once (twice a point, for a phone's screen), and every
/// block is cropped out of it. A block a bitmap picture already shows is
/// left to that picture, which keeps its own bytes.
List<Map<String, Object?>> _saveFigures(
  _Pdfium p,
  Pointer<Void> doc,
  List<_Figure> figures,
  List<_Picture> pictures,
  String dir,
  int from,
) {
  final out = <Map<String, Object?>>[];
  var n = from;
  final pages = <int, List<_Figure>>{};
  for (final f in figures) {
    (pages[f.page] ??= <_Figure>[]).add(f);
  }
  for (final entry in pages.entries) {
    final page = p.loadPage(doc, entry.key);
    if (page == nullptr) continue;
    try {
      final scale = _renderScale(p, page);
      final drawn = _renderPage(p, page, scale);
      if (drawn == null) continue;
      final (rgba, width, height) = drawn;
      for (final f in entry.value) {
        // Mostly bitmaps already: they are kept as they were drawn, and the
        // block would only be the decoration round them.
        if (_picturesCover(f, pictures) > 0.4) continue;
        final x = (f.x * scale).round().clamp(0, width - 1);
        final y = (f.y * scale).round().clamp(0, height - 1);
        final w = (f.w * scale).round().clamp(1, width - x);
        final h = (f.h * scale).round().clamp(1, height - y);
        final cropped = _cropRgba(rgba, width, height, x, y, w, h);
        // The words in the block are read aloud from the text: drawn again
        // inside the picture they would be said twice and read twice. So
        // they are wiped out of it, and the block shrinks to the ink left.
        _wipeWords(cropped, w, h, f, x, y, scale);
        // A bitmap picture inside the block is kept as it is, at its own
        // quality: drawn again from the page it would only repeat it.
        _wipePictures(cropped, w, h, f, pictures, x, y, scale);
        final ink = _inkBox(cropped, w, h);
        if (ink == null) continue;
        final (ix, iy, iw, ih, inkPixels) = ink;
        // A block whose ink was mostly words and bitmaps is a few lines and
        // an icon round an empty space, not a picture.
        if (iw < 16 * scale || ih < 16 * scale) continue;
        if (inkPixels * 100 < iw * ih * 3) continue;
        final cut = _cropRgba(cropped, w, h, ix, iy, iw, ih);
        final shrunk = _shrink(cut, iw, ih);
        n++;
        final name = '$n.png';
        File('$dir/$name').writeAsBytesSync(_encodePng(shrunk.$1, shrunk.$2, shrunk.$3));
        out.add({
          'page': f.page,
          'x': ((x + ix) / scale).round(),
          'y': ((y + iy) / scale).round(),
          'w': (iw / scale).round(),
          'h': (ih / scale).round(),
          'file': name,
          'px': shrunk.$1,
          'py': shrunk.$2,
          'cover': false,
        });
      }
    } finally {
      p.closePage(page);
    }
  }
  return out;
}

/// Fills [rgba] white where [figure]'s words fall: the page's lines, cut
/// down to this block and grown a little so no stroke of a letter stays.
void _wipeWords(
  Uint8List rgba,
  int width,
  int height,
  _Figure figure,
  int left,
  int top,
  double scale,
) {
  for (final word in figure.words) {
    // A line that holds a legend number is kept: the digits point at the
    // parts of the drawing and must stay in the cut. Wiping them would leave
    // the reader with leader lines naming nothing.
    final isLabel = figure.labels.any((l) =>
        word.$2 <= l.y + l.h &&
        word.$2 + word.$4 >= l.y &&
        word.$1 <= l.x + l.w &&
        word.$1 + word.$3 >= l.x);
    if (isLabel) continue;
    final pad = math.max(2.0, word.$4 * 0.08) * scale;
    _fillWhite(
      rgba,
      width,
      height,
      ((word.$1 * scale) - left - pad).floor(),
      ((word.$2 * scale) - top - pad).floor(),
      (((word.$1 + word.$3) * scale) - left + pad).ceil(),
      (((word.$2 + word.$4) * scale) - top + pad).ceil(),
    );
  }
}

/// Fills [rgba] white where a bitmap picture inside [figure] was drawn.
void _wipePictures(
  Uint8List rgba,
  int width,
  int height,
  _Figure figure,
  List<_Picture> pictures,
  int left,
  int top,
  double scale,
) {
  for (final picture in pictures) {
    if (picture.page != figure.page) continue;
    _fillWhite(
      rgba,
      width,
      height,
      ((picture.x * scale) - left).floor() - 2,
      ((picture.y * scale) - top).floor() - 2,
      (((picture.x + picture.w) * scale) - left).ceil() + 2,
      (((picture.y + picture.h) * scale) - top).ceil() + 2,
    );
  }
}

/// Fills the part of [rgba] between ([x1], [y1]) and ([x2], [y2]) white.
void _fillWhite(
  Uint8List rgba,
  int width,
  int height,
  int x1,
  int y1,
  int x2,
  int y2,
) {
  if (x1 < 0) x1 = 0;
  if (y1 < 0) y1 = 0;
  if (x2 > width) x2 = width;
  if (y2 > height) y2 = height;
  for (var y = y1; y < y2; y++) {
    final row = y * width * 4;
    for (var x = x1; x < x2; x++) {
      final i = row + x * 4;
      rgba[i] = 255;
      rgba[i + 1] = 255;
      rgba[i + 2] = 255;
      rgba[i + 3] = 255;
    }
  }
}

/// Where [rgba]'s ink is, as a box inside it and how many pixels of it are
/// inked, or null when there is none: a page's margin, a block that was only
/// words.
(int, int, int, int, int)? _inkBox(Uint8List rgba, int width, int height) {
  var x1 = width, y1 = height, x2 = -1, y2 = -1;
  var count = 0;
  for (var y = 0; y < height; y++) {
    final row = y * width * 4;
    for (var x = 0; x < width; x++) {
      final i = row + x * 4;
      if (rgba[i + 3] > 20 && (rgba[i] < 245 || rgba[i + 1] < 245 || rgba[i + 2] < 245)) {
        count++;
        if (x < x1) x1 = x;
        if (x > x2) x2 = x;
        if (y < y1) y1 = y;
        if (y > y2) y2 = y;
      }
    }
  }
  if (x2 < x1 || y2 < y1) return null;
  return (x1, y1, x2 - x1 + 1, y2 - y1 + 1, count);
}

/// How many pixels a point is drawn at: twice, for a phone's screen, and
/// less on a page too large for that.
double _renderScale(_Pdfium p, Pointer<Void> page) {
  final width = p.pageWidth(page), height = p.pageHeight(page);
  if (width <= 0 || height <= 0) return 2.0;
  const maxSide = 2600.0;
  final longest = math.max(width, height);
  return math.min(2.0, maxSide / longest);
}

/// The page drawn at [scale]: its RGBA pixels, and their size.
(Uint8List, int, int)? _renderPage(_Pdfium p, Pointer<Void> page, double scale) {
  final width = (p.pageWidth(page) * scale).round();
  final height = (p.pageHeight(page) * scale).round();
  if (width <= 0 || height <= 0) return null;
  final bitmap = p.bitmapCreate(width, height, 1);
  if (bitmap == nullptr) return null;
  try {
    p.bitmapFillRect(bitmap, 0, 0, width, height, 0xFFFFFFFF);
    p.renderPageBitmap(bitmap, page, 0, 0, width, height, p.pageRotation(page), 0);
    final buffer = p.bitmapBuffer(bitmap);
    if (buffer == nullptr) return null;
    final rgba = _bitmapToRgba(
        buffer.cast<Uint8>(), width, height, p.bitmapStride(bitmap), p.bitmapFormat(bitmap));
    return rgba == null ? null : (rgba, width, height);
  } finally {
    p.bitmapDestroy(bitmap);
  }
}

/// Whether [rgba] has anything on it: a mask alone, a white wash or an empty
/// page is no picture to show.
bool _hasInk(Uint8List rgba) {
  var seen = 0, ink = 0;
  for (var i = 0; i < rgba.length; i += 4 * 8) {
    seen++;
    if (rgba[i + 3] > 20 && (rgba[i] < 245 || rgba[i + 1] < 245 || rgba[i + 2] < 245)) ink++;
  }
  return seen > 0 && ink * 100 >= seen * 2;
}

/// [rgba]'s [w] x [h] corner at [x], [y], as pixels of its own.
Uint8List _cropRgba(Uint8List rgba, int width, int height, int x, int y, int w, int h) {
  final out = Uint8List(w * h * 4);
  for (var row = 0; row < h; row++) {
    final from = ((y + row) * width + x) * 4;
    out.setRange(row * w * 4, (row + 1) * w * 4, rgba, from);
  }
  return out;
}

/// Reads the page's pictures and where they were drawn.
void _readPictures(
  _Pdfium p,
  Pointer<Void> page,
  _Geometry geom,
  int pageIndex,
  List<_Picture> out,
) {
  final count = p.pageCountObjects(page);
  for (var i = 0; i < count; i++) {
    final object = p.pageGetObject(page, i);
    if (object == nullptr) continue;
    if (p.pageObjType(object) != 3) continue; // FPDF_PAGEOBJ_IMAGE
    if (!p.pageObjBounds(object)) continue;
    final x1 = geom.x(p.boundsLeft, p.boundsBottom), y1 = geom.y(p.boundsLeft, p.boundsBottom);
    final x2 = geom.x(p.boundsRight, p.boundsTop), y2 = geom.y(p.boundsRight, p.boundsTop);
    final x = math.min(x1, x2), y = math.min(y1, y2);
    final w = (math.max(x1, x2) - x).abs(), h = (math.max(y1, y2) - y).abs();
    if (w <= 0 || h <= 0) continue;
    out.add(_Picture(pageIndex, i, x, y, w, h, p.imageFilterCount(object)));
  }
}

/// The pictures worth keeping: not decoration, not a logo repeated on every
/// page, and at most 400 of them. The one filling the first page is the
/// book's cover.
List<Map<String, Object?>> _keepImages(
  _Pdfium p,
  Pointer<Void> doc,
  List<_Picture> pictures,
  List<_Figure> figures,
  String? dir,
) {
  const maxPictures = 400;
  final places = <String, Set<int>>{};
  for (final picture in pictures) {
    (places[_place(picture)] ??= <int>{}).add(picture.page);
  }
  final pageCount = pictures.fold<int>(0, (n, picture) => math.max(n, picture.page + 1));
  final repeatsOn = math.max(3, (pageCount * 35) ~/ 100);
  final sizes = <int, (double, double)>{};
  for (final picture in pictures) {
    sizes.putIfAbsent(picture.page, () => p.pageSizeOf(doc, picture.page));
  }
  _Picture? cover;
  final first = sizes[0];
  if (first != null && first.$1 > 0 && first.$2 > 0) {
    final area = first.$1 * first.$2;
    for (final picture in pictures) {
      if (picture.page != 0) continue;
      if (picture.w < 24 || picture.h < 24) continue;
      if (picture.w * picture.h < area * 0.5) continue;
      if (cover == null || picture.w * picture.h > cover.w * cover.h) cover = picture;
    }
  }

  final kept = <_Picture>[];
  final used = <String>{};
  for (final picture in pictures) {
    if (kept.length >= maxPictures) break;
    final size = sizes[picture.page];
    if (size == null) continue;
    final (pw, ph) = size;
    if (pw <= 0 || ph <= 0) continue;
    final area = picture.w * picture.h;
    final pageArea = pw * ph;
    if (picture.w < 24 || picture.h < 24) continue;
    if (area < pageArea * 0.008) continue;
    final isCover = identical(picture, cover);
    if (!isCover && area > pageArea * 0.9) continue;
    if (area < pageArea * 0.2 && (picture.y < ph * 0.045 || picture.y + picture.h > ph * 0.955)) {
      continue;
    }
    final place = _place(picture);
    if (!used.add(place)) continue;
    if ((places[place]?.length ?? 0) >= repeatsOn) continue;
    kept.add(picture);
  }
  kept.sort((a, b) {
    final d = a.page.compareTo(b.page);
    if (d != 0) return d;
    final e = a.y.compareTo(b.y);
    return e != 0 ? e : a.x.compareTo(b.x);
  });

  final out = <Map<String, Object?>>[];
  if (dir == null) return out;
  Directory(dir).createSync(recursive: true);
  var n = 0;
  for (final picture in kept) {
    final saved = _savePicture(p, doc, picture, dir, n + 1);
    if (saved == null) continue;
    n++;
    out.add({
      'page': picture.page,
      'x': picture.x.round(),
      'y': picture.y.round(),
      'w': picture.w.round(),
      'h': picture.h.round(),
      'file': saved.$1,
      'px': saved.$2,
      'py': saved.$3,
      'cover': identical(picture, cover),
    });
  }
  // A diagram or a screenshot drawn in vectors is no image object at all:
  // it is cut from the page's own rendering, where it was drawn.
  out.addAll(_saveFigures(p, doc, _onceFigures(p, doc, figures), kept, dir, n));
  out.sort((a, b) {
    final byPage = (a['page'] as int).compareTo(b['page'] as int);
    if (byPage != 0) return byPage;
    final byY = (a['y'] as int).compareTo(b['y'] as int);
    return byY != 0 ? byY : (a['x'] as int).compareTo(b['x'] as int);
  });
  return out;
}

/// A picture's place, rounded to four points: the same logo on many pages
/// shares it.
String _place(_Picture picture) {
  const step = 4.0;
  int r(double v) => (v / step).round();
  return '${r(picture.x)}:${r(picture.y)}:${r(picture.w)}:${r(picture.h)}';
}

/// Writes [picture] into [dir] as `n.jpg` or `n.png`; null when it cannot be
/// read, or is a sliver of an image (an empty mask). PDFium has closed the
/// page by now, so it is loaded again for the picture's object.
(String name, int px, int py)? _savePicture(
  _Pdfium p,
  Pointer<Void> doc,
  _Picture picture,
  String dir,
  int n,
) {
  final page = p.loadPage(doc, picture.page);
  if (page == nullptr) return null;
  try {
    final object = p.pageGetObject(page, picture.index);
    if (object == nullptr) return null;
    // The picture's own bytes where they are a JPEG: no re-encoding, no loss.
    if (picture.filterCount == 1 && p.imageFilter(object) == 'DCTDecode') {
      final length = p.imageDataRaw(object, nullptr, 0);
      if (length > 512) {
        final buffer = malloc<Uint8>(length);
        try {
          final got = p.imageDataRaw(object, buffer, length);
          if (got == length) {
            final size = _jpegSize(buffer.asTypedList(length));
            if (size != null) {
              final name = '$n.jpg';
              File('$dir/$name').writeAsBytesSync(buffer.asTypedList(length));
              return (name, size.$1, size.$2);
            }
          }
        } finally {
          malloc.free(buffer);
        }
      }
    }
    final bitmap = p.imageRenderedBitmap(doc, page, object);
    if (bitmap == nullptr) return null;
    try {
      final width = p.bitmapWidth(bitmap);
      final height = p.bitmapHeight(bitmap);
      final stride = p.bitmapStride(bitmap);
      final format = p.bitmapFormat(bitmap);
      if (width <= 0 || height <= 0) return null;
      final buffer = p.bitmapBuffer(bitmap);
      if (buffer == nullptr) return null;
      final rgba = _bitmapToRgba(buffer.cast<Uint8>(), width, height, stride, format);
      if (rgba == null) return null;
      final shrunk = _shrink(rgba, width, height);
      if (!_hasInk(shrunk.$3)) return null;
      final name = '$n.png';
      File('$dir/$name').writeAsBytesSync(_encodePng(shrunk.$1, shrunk.$2, shrunk.$3));
      return (name, shrunk.$1, shrunk.$2);
    } finally {
      p.bitmapDestroy(bitmap);
    }
  } finally {
    p.closePage(page);
  }
}

/// Converts PDFium's bitmap [format] to straight RGBA.
Uint8List? _bitmapToRgba(Pointer<Uint8> data, int width, int height, int stride, int format) {
  final out = Uint8List(width * height * 4);
  final bytes = data.asTypedList(stride * height);
  for (var y = 0; y < height; y++) {
    final row = y * stride;
    final to = y * width * 4;
    switch (format) {
      case 1: // Gray
        for (var x = 0; x < width; x++) {
          final v = bytes[row + x];
          out[to + x * 4] = v;
          out[to + x * 4 + 1] = v;
          out[to + x * 4 + 2] = v;
          out[to + x * 4 + 3] = 255;
        }
      case 2: // BGR
        for (var x = 0; x < width; x++) {
          final at = row + x * 3;
          out[to + x * 4] = bytes[at + 2];
          out[to + x * 4 + 1] = bytes[at + 1];
          out[to + x * 4 + 2] = bytes[at];
          out[to + x * 4 + 3] = 255;
        }
      case 3: // BGRx
      case 4: // BGRA
      case 5: // BGRA, premultiplied
        final alpha = format == 4 || format == 5;
        final premultiplied = format == 5;
        for (var x = 0; x < width; x++) {
          final at = row + x * 4;
          final a = alpha ? bytes[at + 3] : 255;
          int straight(int c) {
            if (!premultiplied || a == 0 || a == 255) return c;
            return math.min(255, (c * 255 + a ~/ 2) ~/ a);
          }

          out[to + x * 4] = straight(bytes[at + 2]);
          out[to + x * 4 + 1] = straight(bytes[at + 1]);
          out[to + x * 4 + 2] = straight(bytes[at]);
          out[to + x * 4 + 3] = a;
        }
      default:
        return null;
    }
  }
  return out;
}

/// [rgba] no wider or taller than 2000 pixels, by taking every other pixel.
(int, int, Uint8List) _shrink(Uint8List rgba, int width, int height) {
  const maxSide = 2000;
  final long = math.max(width, height);
  if (long <= maxSide) return (width, height, rgba);
  final step = (long / maxSide).ceil();
  final w = (width / step).ceil();
  final h = (height / step).ceil();
  final out = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    final from = math.min(height - 1, y * step);
    for (var x = 0; x < w; x++) {
      final fx = math.min(width - 1, x * step);
      final a = (from * width + fx) * 4;
      final b = (y * w + x) * 4;
      out[b] = rgba[a];
      out[b + 1] = rgba[a + 1];
      out[b + 2] = rgba[a + 2];
      out[b + 3] = rgba[a + 3];
    }
  }
  return (w, h, out);
}

/// A PNG of [rgba]: what a diagram or a screenshot is kept in (a photograph
/// comes back as its own JPEG, above).
Uint8List _encodePng(int width, int height, Uint8List rgba) {
  final raw = Uint8List((width * 4 + 1) * height);
  for (var y = 0; y < height; y++) {
    raw[y * (width * 4 + 1)] = 0; // filter: none
    raw.setRange(
      y * (width * 4 + 1) + 1,
      (y + 1) * (width * 4 + 1),
      rgba,
      y * width * 4,
    );
  }
  final out = BytesBuilder(copy: false);
  void chunk(String type, List<int> data) {
    int crcOf(List<int> bytes) {
      var crc = 0xFFFFFFFF;
      for (final b in bytes) {
        crc = _crcTable[(crc ^ b) & 0xFF] ^ (crc >> 8);
      }
      return crc ^ 0xFFFFFFFF;
    }

    final body = [...type.codeUnits, ...data];
    out
      ..add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List())
      ..add(body)
      ..add((ByteData(4)..setUint32(0, crcOf(body))).buffer.asUint8List());
  }

  out.add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  final header = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 6) // colour type: RGBA
    ..setUint8(10, 0) // compression
    ..setUint8(11, 0) // filter
    ..setUint8(12, 0); // interlace
  chunk('IHDR', header.buffer.asUint8List());
  chunk('IDAT', Uint8List.fromList(ZLibCodec(level: 6).encode(raw)));
  chunk('IEND', const []);
  return out.takeBytes();
}

final _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

/// The width and height of a JPEG's frame, from its SOF marker.
(int, int)? _jpegSize(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) return null;
  var i = 2;
  while (i + 9 < bytes.length) {
    if (bytes[i] != 0xFF) {
      i++;
      continue;
    }
    final marker = bytes[i + 1];
    if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
      i += 2;
      continue;
    }
    if (marker == 0xD9 || marker == 0xDA) return null;
    final length = (bytes[i + 2] << 8) | bytes[i + 3];
    if (marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC) {
      final height = (bytes[i + 5] << 8) | bytes[i + 6];
      final width = (bytes[i + 7] << 8) | bytes[i + 8];
      if (width > 0 && height > 0) return (width, height);
      return null;
    }
    i += 2 + length;
  }
  return null;
}

/// The document's bookmarks, every level in order.
List<PdfiumBookmark> _bookmarks(_Pdfium p, Pointer<Void> doc) {
  final out = <PdfiumBookmark>[];
  void walk(Pointer<Void> parent, int level) {
    if (level > 24) return;
    var bookmark = p.bookmarkFirstChild(doc, parent);
    var guard = 0;
    while (bookmark != nullptr && out.length < 5000 && guard++ < 5000) {
      final title = p.bookmarkTitle(bookmark);
      final page = _bookmarkPage(p, doc, bookmark);
      if (title.isNotEmpty) out.add((title: title, page: page, level: level));
      walk(bookmark, level + 1);
      bookmark = p.bookmarkNextSibling(doc, bookmark);
    }
  }

  walk(nullptr, 0);
  return out;
}

int _bookmarkPage(_Pdfium p, Pointer<Void> doc, Pointer<Void> bookmark) {
  var dest = p.bookmarkDest(doc, bookmark);
  if (dest == nullptr) {
    final action = p.bookmarkAction(bookmark);
    if (action != nullptr) dest = p.actionDest(doc, action);
  }
  if (dest == nullptr) return -1;
  return p.destPageIndex(doc, dest);
}

/// A document information string ("Title"), decoded from PDFium's UTF-16.
String? _meta(_Pdfium p, Pointer<Void> doc, String tag) {
  final name = tag.toNativeUtf8();
  try {
    final length = p.metaText(doc, name.cast(), nullptr, 0);
    if (length <= 2) return null;
    final buffer = malloc<Uint8>(length);
    try {
      final got = p.metaText(doc, name.cast(), buffer, length);
      if (got <= 2) return null;
      return _utf16(buffer, got, trim: true);
    } finally {
      malloc.free(buffer);
    }
  } finally {
    malloc.free(name);
  }
}

/// UTF-16LE bytes, as PDFium returns a title or a bookmark, to a string.
String _utf16(Pointer<Uint8> buffer, int length, {bool trim = false}) {
  final bytes = buffer.asTypedList(length);
  final units = <int>[
    for (var i = 0; i + 1 < bytes.length; i += 2) bytes[i] | (bytes[i + 1] << 8),
  ];
  while (units.isNotEmpty && units.last == 0) {
    units.removeLast();
  }
  final text = String.fromCharCodes(units);
  return trim ? text.trim() : text;
}

/// A page's place on the page, in top-down points.
class _Geometry {
  _Geometry(this.p, this.page) {
    width = p.pageWidth(page);
    height = p.pageHeight(page);
    final rotation = p.pageRotation(page) & 3;
    // PDFium's page size is the size as displayed; its PageToDevice applies
    // the page's own rotation, so the rotation asked for is the one that
    // undoes it.
    rotateTo = (4 - rotation) % 4;
    // In tenths of a point, so the conversion keeps a tenth (a whole point
    // would blur a 9.5pt line's place).
    sizeX = (width * 10).round();
    sizeY = (height * 10).round();
    if (rotateTo == 0) {
      p.pageToDevice(page, 0, 0, sizeX, sizeY, rotateTo, 0, 0);
      _offX = p.deviceX / 10.0;
      _offY = p.deviceY / 10.0;
    }
  }

  final _Pdfium p;
  final Pointer<Void> page;
  late final double width;
  late final double height;
  late final int rotateTo;
  late final int sizeX;
  late final int sizeY;
  double _offX = 0, _offY = 0;

  double x(double pageX, double pageY) {
    if (rotateTo != 0) {
      p.pageToDevice(page, 0, 0, sizeX, sizeY, rotateTo, pageX, pageY);
      return p.deviceX / 10.0;
    }
    return pageX + _offX;
  }

  double y(double pageX, double pageY) {
    if (rotateTo != 0) {
      p.pageToDevice(page, 0, 0, sizeX, sizeY, rotateTo, pageX, pageY);
      return p.deviceY / 10.0;
    }
    return _offY - pageY;
  }
}

/// The PDFium library, loaded once per isolate, and its C functions.
/// PDFium's FS_MATRIX: a form's own transform.
final class _FsMatrix extends Struct {
  @Float()
  external double a;
  @Float()
  external double b;
  @Float()
  external double c;
  @Float()
  external double d;
  @Float()
  external double e;
  @Float()
  external double f;
}

class _Pdfium {
  _Pdfium._(this.lib) {
    initLibrary();
  }

  static _Pdfium? _instance;

  static _Pdfium get instance => _instance ??= _open();

  static _Pdfium _open() {
    final candidates = <String>[
      if (Platform.environment['TV_PDFIUM_LIB'] case final path? when path.isNotEmpty) path,
      if (Platform.isAndroid || Platform.isLinux) 'libpdfium.so',
      if (Platform.isMacOS) 'libpdfium.dylib',
      if (Platform.isWindows) 'pdfium.dll',
    ];
    Object? last;
    for (final path in candidates) {
      try {
        return _Pdfium._(DynamicLibrary.open(path));
      } on Object catch (e) {
        last = e;
      }
    }
    throw PdfiumUnavailable(
      'PDFium is not available in this build (${last ?? 'no library to open'}).',
    );
  }

  final DynamicLibrary lib;

  late final void Function() initLibrary =
      lib.lookupFunction<Void Function(), void Function()>('FPDF_InitLibrary');
  late final int Function() getLastError =
      lib.lookupFunction<Uint32 Function(), int Function()>('FPDF_GetLastError');
  late final Pointer<Void> Function(Pointer<Uint8>, int, Pointer<Utf8>) loadMemDocument =
      lib.lookupFunction<Pointer<Void> Function(Pointer<Uint8>, Int32, Pointer<Utf8>),
          Pointer<Void> Function(Pointer<Uint8>, int, Pointer<Utf8>)>('FPDF_LoadMemDocument');
  late final void Function(Pointer<Void>) closeDocument =
      lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
          'FPDF_CloseDocument');
  late final int Function(Pointer<Void>) getPageCount =
      lib.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
          'FPDF_GetPageCount');
  late final Pointer<Void> Function(Pointer<Void>, int) loadPage =
      lib.lookupFunction<Pointer<Void> Function(Pointer<Void>, Int32),
          Pointer<Void> Function(Pointer<Void>, int)>('FPDF_LoadPage');
  late final void Function(Pointer<Void>) closePage =
      lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
          'FPDF_ClosePage');
  late final double Function(Pointer<Void>) pageWidth =
      lib.lookupFunction<Float Function(Pointer<Void>), double Function(Pointer<Void>)>(
          'FPDF_GetPageWidthF');
  late final double Function(Pointer<Void>) pageHeight =
      lib.lookupFunction<Float Function(Pointer<Void>), double Function(Pointer<Void>)>(
          'FPDF_GetPageHeightF');
  late final int Function(Pointer<Void>) pageRotation =
      lib.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
          'FPDFPage_GetRotation');

  final Pointer<Int32> _deviceX = calloc<Int32>();
  final Pointer<Int32> _deviceY = calloc<Int32>();
  late final _pageToDeviceFn = lib.lookupFunction<
      Int32 Function(Pointer<Void>, Int32, Int32, Int32, Int32, Int32, Double, Double,
          Pointer<Int32>, Pointer<Int32>),
      int Function(Pointer<Void>, int, int, int, int, int, double, double, Pointer<Int32>,
          Pointer<Int32>)>('FPDF_PageToDevice');

  void pageToDevice(
    Pointer<Void> page,
    int startX,
    int startY,
    int sizeX,
    int sizeY,
    int rotate,
    double x,
    double y,
  ) {
    _pageToDeviceFn(page, startX, startY, sizeX, sizeY, rotate, x, y, _deviceX, _deviceY);
  }

  int get deviceX => _deviceX.value;
  int get deviceY => _deviceY.value;

  late final Pointer<Void> Function(Pointer<Void>) textLoadPage =
      lib.lookupFunction<Pointer<Void> Function(Pointer<Void>), Pointer<Void> Function(Pointer<Void>)>(
          'FPDFText_LoadPage');
  late final void Function(Pointer<Void>) textClosePage =
      lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
          'FPDFText_ClosePage');
  late final int Function(Pointer<Void>) textCountChars =
      lib.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
          'FPDFText_CountChars');
  late final int Function(Pointer<Void>, int) textUnicode =
      lib.lookupFunction<Uint32 Function(Pointer<Void>, Int32), int Function(Pointer<Void>, int)>(
          'FPDFText_GetUnicode');
  late final double Function(Pointer<Void>, int) textFontSize =
      lib.lookupFunction<Double Function(Pointer<Void>, Int32), double Function(Pointer<Void>, int)>(
          'FPDFText_GetFontSize');

  final Pointer<Double> _l = calloc<Double>();
  final Pointer<Double> _r = calloc<Double>();
  final Pointer<Double> _b = calloc<Double>();
  final Pointer<Double> _t = calloc<Double>();
  final Pointer<Double> _ox = calloc<Double>();
  final Pointer<Double> _oy = calloc<Double>();

  double get boxLeft => _l.value;
  double get boxRight => _r.value;
  double get boxBottom => _b.value;
  double get boxTop => _t.value;
  double get originX => _ox.value;
  double get originY => _oy.value;

  late final _charBoxFn = lib.lookupFunction<
      Int32 Function(Pointer<Void>, Int32, Pointer<Double>, Pointer<Double>, Pointer<Double>,
          Pointer<Double>),
      int Function(Pointer<Void>, int, Pointer<Double>, Pointer<Double>, Pointer<Double>,
          Pointer<Double>)>('FPDFText_GetCharBox');
  late final _charOriginFn = lib.lookupFunction<
      Int32 Function(Pointer<Void>, Int32, Pointer<Double>, Pointer<Double>),
      int Function(Pointer<Void>, int, Pointer<Double>, Pointer<Double>)>(
    'FPDFText_GetCharOrigin',
  );

  bool textCharBox(Pointer<Void> textPage, int index) =>
      _charBoxFn(textPage, index, _l, _r, _b, _t) != 0;

  bool textCharOrigin(Pointer<Void> textPage, int index) =>
      _charOriginFn(textPage, index, _ox, _oy) != 0;

  late final int Function(Pointer<Void>) pageCountObjects =
      lib.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
          'FPDFPage_CountObjects');
  late final Pointer<Void> Function(Pointer<Void>, int) pageGetObject =
      lib.lookupFunction<Pointer<Void> Function(Pointer<Void>, Int32),
          Pointer<Void> Function(Pointer<Void>, int)>('FPDFPage_GetObject');
  late final int Function(Pointer<Void>) pageObjType =
      lib.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
          'FPDFPageObj_GetType');

  final Pointer<Float> _bl = calloc<Float>();
  final Pointer<Float> _bb = calloc<Float>();
  final Pointer<Float> _br = calloc<Float>();
  final Pointer<Float> _bt = calloc<Float>();
  double get boundsLeft => _bl.value;
  double get boundsBottom => _bb.value;
  double get boundsRight => _br.value;
  double get boundsTop => _bt.value;

  late final _boundsFn = lib.lookupFunction<
      Int32 Function(Pointer<Void>, Pointer<Float>, Pointer<Float>, Pointer<Float>,
          Pointer<Float>),
      int Function(Pointer<Void>, Pointer<Float>, Pointer<Float>, Pointer<Float>,
          Pointer<Float>)>('FPDFPageObj_GetBounds');

  bool pageObjBounds(Pointer<Void> object) => _boundsFn(object, _bl, _bb, _br, _bt) != 0;

  late final int Function(Pointer<Void>) imageFilterCount =
      lib.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
          'FPDFImageObj_GetImageFilterCount');
  late final _filterFn = lib.lookupFunction<Size Function(Pointer<Void>, Pointer<Uint8>, Size),
      int Function(Pointer<Void>, Pointer<Uint8>, int)>('FPDFImageObj_GetImageFilter');
  late final _rawFn = lib.lookupFunction<Size Function(Pointer<Void>, Pointer<Uint8>, Size),
      int Function(Pointer<Void>, Pointer<Uint8>, int)>('FPDFImageObj_GetImageDataRaw');

  String? imageFilter(Pointer<Void> object) {
    final length = _filterFn(object, nullptr, 0);
    if (length <= 1) return null;
    final buffer = malloc<Uint8>(length);
    try {
      _filterFn(object, buffer, length);
      return String.fromCharCodes(buffer.asTypedList(length).takeWhile((b) => b != 0));
    } finally {
      malloc.free(buffer);
    }
  }

  int imageDataRaw(Pointer<Void> object, Pointer<Uint8> buffer, int length) =>
      _rawFn(object, buffer, length);

  late final Pointer<Void> Function(Pointer<Void>, Pointer<Void>, Pointer<Void>)
      imageRenderedBitmap = lib.lookupFunction<
          Pointer<Void> Function(Pointer<Void>, Pointer<Void>, Pointer<Void>),
          Pointer<Void> Function(Pointer<Void>, Pointer<Void>, Pointer<Void>)>(
      'FPDFImageObj_GetRenderedBitmap');

  late final void Function(Pointer<Void>) bitmapDestroy =
      lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>(
          'FPDFBitmap_Destroy');
  late final int Function(Pointer<Void>) bitmapWidth =
      lib.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
          'FPDFBitmap_GetWidth');
  late final int Function(Pointer<Void>) bitmapHeight =
      lib.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
          'FPDFBitmap_GetHeight');
  late final int Function(Pointer<Void>) bitmapStride =
      lib.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
          'FPDFBitmap_GetStride');
  late final int Function(Pointer<Void>) bitmapFormat =
      lib.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
          'FPDFBitmap_GetFormat');
  late final Pointer<Void> Function(Pointer<Void>) bitmapBuffer =
      lib.lookupFunction<Pointer<Void> Function(Pointer<Void>), Pointer<Void> Function(Pointer<Void>)>(
          'FPDFBitmap_GetBuffer');

  late final Pointer<Void> Function(int, int, int) bitmapCreate =
      lib.lookupFunction<Pointer<Void> Function(Int32, Int32, Int32),
          Pointer<Void> Function(int, int, int)>('FPDFBitmap_Create');
  late final void Function(Pointer<Void>, int, int, int, int, int) bitmapFillRect =
      lib.lookupFunction<Void Function(Pointer<Void>, Int32, Int32, Int32, Int32, Uint32),
          void Function(Pointer<Void>, int, int, int, int, int)>('FPDFBitmap_FillRect');
  late final void Function(Pointer<Void>, Pointer<Void>, int, int, int, int, int, int)
      renderPageBitmap = lib.lookupFunction<
          Void Function(Pointer<Void>, Pointer<Void>, Int32, Int32, Int32, Int32, Int32, Int32),
          void Function(Pointer<Void>, Pointer<Void>, int, int, int, int, int, int)>(
      'FPDF_RenderPageBitmap');

  late final int Function(Pointer<Void>) formCountObjects =
      lib.lookupFunction<Int32 Function(Pointer<Void>), int Function(Pointer<Void>)>(
          'FPDFFormObj_CountObjects');
  late final Pointer<Void> Function(Pointer<Void>, int) formGetObject =
      lib.lookupFunction<Pointer<Void> Function(Pointer<Void>, Int32),
          Pointer<Void> Function(Pointer<Void>, int)>('FPDFFormObj_GetObject');
  late final _formMatrixFn = lib.lookupFunction<
      Int32 Function(Pointer<Void>, Pointer<_FsMatrix>),
      int Function(Pointer<Void>, Pointer<_FsMatrix>)>('FPDFPageObj_GetMatrix');
  late final Pointer<_FsMatrix> _formMatrix = calloc<_FsMatrix>();

  /// A form's own transform, page coordinates into the form's: null when it
  /// has none (the identity).
  (double, double, double, double, double, double)? formMatrix(Pointer<Void> form) {
    if (_formMatrixFn(form, _formMatrix) == 0) return null;
    final m = _formMatrix.ref;
    return (m.a, m.b, m.c, m.d, m.e, m.f);
  }

  (double, double) pageSizeOf(Pointer<Void> doc, int index) {
    final page = loadPage(doc, index);
    try {
      return (pageWidth(page), pageHeight(page));
    } finally {
      closePage(page);
    }
  }

  late final Pointer<Void> Function(Pointer<Void>, Pointer<Void>) bookmarkFirstChild =
      lib.lookupFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Void>),
          Pointer<Void> Function(Pointer<Void>, Pointer<Void>)>(
      'FPDFBookmark_GetFirstChild');
  late final Pointer<Void> Function(Pointer<Void>, Pointer<Void>) bookmarkNextSibling =
      lib.lookupFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Void>),
          Pointer<Void> Function(Pointer<Void>, Pointer<Void>)>(
      'FPDFBookmark_GetNextSibling');
  late final Pointer<Void> Function(Pointer<Void>, Pointer<Void>) bookmarkDest =
      lib.lookupFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Void>),
          Pointer<Void> Function(Pointer<Void>, Pointer<Void>)>(
      'FPDFBookmark_GetDest');
  late final Pointer<Void> Function(Pointer<Void>) bookmarkAction =
      lib.lookupFunction<Pointer<Void> Function(Pointer<Void>), Pointer<Void> Function(Pointer<Void>)>(
          'FPDFBookmark_GetAction');
  late final Pointer<Void> Function(Pointer<Void>, Pointer<Void>) actionDest =
      lib.lookupFunction<Pointer<Void> Function(Pointer<Void>, Pointer<Void>),
          Pointer<Void> Function(Pointer<Void>, Pointer<Void>)>(
      'FPDFAction_GetDest');
  late final int Function(Pointer<Void>, Pointer<Void>) destPageIndex =
      lib.lookupFunction<Int32 Function(Pointer<Void>, Pointer<Void>),
          int Function(Pointer<Void>, Pointer<Void>)>(
      'FPDFDest_GetDestPageIndex');
  late final _metaFn = lib.lookupFunction<Size Function(Pointer<Void>, Pointer<Uint8>, Pointer<Uint8>, Size),
      int Function(Pointer<Void>, Pointer<Uint8>, Pointer<Uint8>, int)>('FPDF_GetMetaText');

  int metaText(Pointer<Void> doc, Pointer<Uint8> tag, Pointer<Uint8> buffer, int length) =>
      _metaFn(doc, tag, buffer, length);

  late final _titleFn = lib.lookupFunction<Size Function(Pointer<Void>, Pointer<Uint8>, Size),
      int Function(Pointer<Void>, Pointer<Uint8>, int)>('FPDFBookmark_GetTitle');

  String bookmarkTitle(Pointer<Void> bookmark) {
    final length = _titleFn(bookmark, nullptr, 0);
    if (length <= 2) return '';
    final buffer = malloc<Uint8>(length);
    try {
      final got = _titleFn(bookmark, buffer, length);
      if (got <= 2) return '';
      return _utf16(buffer, got, trim: true);
    } finally {
      malloc.free(buffer);
    }
  }
}
