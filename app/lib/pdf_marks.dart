import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:tomevoice_document/tomevoice_document.dart';

/// Where one sentence sits on a PDF's page, in points from its top left.
///
/// A sentence may run over more than one line, and over a page break: the
/// boxes are every line it covers on [page], in reading order.
class PdfMark {
  const PdfMark(this.page, this.boxes);

  final int page;
  final List<Rect> boxes;
}

/// Where the words the voice reads sit on the PDF's own pages.
///
/// The platform reads the PDF twice for this (PdfText.kt): once for the
/// words, which become the book, and once into [json] — its text, and every
/// line's place in points — kept beside the book as pdftext.json. The
/// sentences the reader has came from those same lines, so each one is
/// found on its page by its words, and the lines it covers are marked where
/// the page shows them. Nothing is re-laid out: the page is the page.
///
/// Sentences are found in order, one after another through the whole book:
/// a sentence said twice is marked where it is said the second time, not at
/// its first look-alike.
class PdfMarks {
  PdfMarks._(this.layout, this._ranges, this._pages);

  final ReadingLayout layout;

  /// unit -> where it is printed (null: not found, e.g. words the page
  /// does not show).
  final List<_Range?> _ranges;

  final List<_PageLines?> _pages;

  /// The marks for [layout] from a pdftext.json's contents; null when the
  /// file says nothing usable (an older extraction, or a scan's pages).
  static PdfMarks? from(ReadingLayout layout, Map<String, Object?> json) {
    final text = json['text'];
    final raw = json['layout'];
    if (text is! String || raw is! List) return null;
    final pageTexts = text.split('\u000C');
    final pages = <_PageLines?>[];
    for (var p = 0; p < raw.length && p < pageTexts.length; p++) {
      final lines = <String>[];
      for (final chunk in pageTexts[p].split('\u2029')) {
        for (final line in chunk.split('\n')) {
          if (line.isNotEmpty) lines.add(line);
        }
      }
      final at = raw[p];
      // The layout and the text are of the same extraction; where they do
      // not agree (a page read by an older platform), that page is not
      // marked, and the words are still read.
      if (at is! List || at.length != lines.length * 5 || lines.isEmpty) {
        pages.add(null);
        continue;
      }
      final boxes = <Rect>[];
      for (var i = 0; i < lines.length; i++) {
        final x = (at[i * 5] as num).toDouble();
        final y = (at[i * 5 + 1] as num).toDouble();
        final w = (at[i * 5 + 2] as num).toDouble();
        final size = (at[i * 5 + 3] as num).toDouble() / 10;
        if (size <= 0) {
          boxes.add(Rect.zero);
          continue;
        }
        // The baseline is the line's foot: the mark rises over the print's
        // body and a little under it.
        boxes.add(Rect.fromLTWH(x, y - size * 0.82, math.max(w, size * 0.4), size * 1.02));
      }
      pages.add(_PageLines(lines, boxes));
    }
    if (pages.isEmpty) return null;

    // Every page's words as one stream, so the sentences are found in the
    // order they are read; where each page and each of its lines begins in
    // it, so a place in it is a page and a line again.
    final words = StringBuffer();
    final pageStart = <int>[];
    final lineStart = <List<int>>[];
    for (var p = 0; p < pages.length; p++) {
      final lines = pages[p];
      pageStart.add(words.length);
      final starts = <int>[];
      lineStart.add(starts);
      if (lines == null) continue;
      for (var i = 0; i < lines.texts.length; i++) {
        starts.add(words.length);
        final line = lines.texts[i];
        for (var k = 0; k < line.length; k++) {
          if (_skipped(line.codeUnitAt(k))) continue;
          words.writeCharCode(line.codeUnitAt(k));
        }
      }
    }
    final hay = words.toString();
    int pageAt(int i) => _index(pageStart, i);
    int lineAt(int page, int i) => _index(lineStart[page], i);
    final ranges = List<_Range?>.filled(layout.units.length, null);
    var from = 0;
    for (var u = 0; u < layout.units.length; u++) {
      final key = _normalise(layout.units[u].text);
      if (key.length < 2) continue;
      final found = _find(hay, key, from);
      if (found == null) continue;
      final at = found.$1;
      final last = math.min(at + found.$2 - 1, hay.length - 1);
      final toPage = pageAt(last);
      ranges[u] = _Range(pageAt(at), lineAt(pageAt(at), at), toPage, lineAt(toPage, last));
      from = last + 1;
    }
    return PdfMarks._(layout, ranges, pages);
  }

  /// [key]'s first words looked for in [hay] from [from], with how much of
  /// it was found there: a sentence often opens with a quotation mark or a
  /// page's furniture that the book left out, so its first words are enough
  /// to find it. Null when it is not there.
  static (int, int)? _find(String hay, String key, int from) {
    for (final n in const [24, 16, 12, 8, 6]) {
      if (key.length < n) continue;
      final at = hay.indexOf(key.substring(0, n), from);
      if (at < 0) continue;
      return (at, hay.startsWith(key, at) ? key.length : n);
    }
    var at = hay.indexOf(key, from);
    if (at < 0 && from > 0) at = hay.indexOf(key);
    return at < 0 ? null : (at, key.length);
  }

  int? _cachedUnit;
  PdfMark? _cachedMark;

  /// The sentence [unit]'s place on a page, looked for on the page it is
  /// kept on, then the one after and before it (a paragraph that runs over
  /// a page break is kept on the page it began on).
  PdfMark? markFor(int unit) {
    if (_cachedUnit == unit) return _cachedMark;
    _cachedUnit = unit;
    return _cachedMark = _markOf(unit);
  }

  /// The page [unit] is shown on, as the words put it: the page kept for it
  /// when the words are not found there.
  int? pageOf(int unit) {
    if (layout.units.isEmpty) return null;
    final u = unit.clamp(0, layout.units.length - 1);
    final mark = markFor(u);
    if (mark != null) return mark.page;
    return u < layout.unitPage.length ? layout.unitPage[u] : null;
  }

  PdfMark? _markOf(int unit) {
    if (unit < 0 || unit >= _ranges.length) return null;
    final range = _ranges[unit];
    if (range == null) return null;
    final lines = _pages[range.fromPage];
    if (lines == null) return null;
    final end = range.fromPage == range.toPage ? range.toLine : lines.boxes.length - 1;
    final boxes = <Rect>[
      for (var i = range.fromLine; i <= end && i < lines.boxes.length; i++)
        if (lines.boxes[i].width > 0) lines.boxes[i],
    ];
    if (boxes.isEmpty) return null;
    return PdfMark(range.fromPage, boxes);
  }

  /// The sentence at [point] on [page]: the one whose lines hold it, else
  /// the one nearest above or below it. Null when the page's words were not
  /// matched (a two-column page, say): the page is then read from its top.
  int? unitAt(int page, Offset point) {
    final lines = page >= 0 && page < _pages.length ? _pages[page] : null;
    if (lines == null || lines.boxes.isEmpty) return null;
    var nearest = -1;
    var best = double.infinity;
    for (var i = 0; i < lines.boxes.length; i++) {
      final r = lines.boxes[i];
      if (r.width <= 0) continue;
      final dx = point.dx < r.left ? r.left - point.dx : (point.dx > r.right ? point.dx - r.right : 0.0);
      final dy = point.dy < r.top ? r.top - point.dy : (point.dy > r.bottom ? point.dy - r.bottom : 0.0);
      final d = dx * dx + dy * dy;
      if (d < best) {
        best = d;
        nearest = i;
      }
    }
    if (nearest < 0) return null;
    int? above;
    int? below;
    for (var u = 0; u < _ranges.length; u++) {
      final r = _ranges[u];
      if (r == null || page < r.fromPage || page > r.toPage) continue;
      final first = page == r.fromPage ? r.fromLine : 0;
      final last = page == r.toPage ? r.toLine : _lineCount(page) - 1;
      if (nearest >= first && nearest <= last) return u;
      if (last < nearest) above = u;
      if (first > nearest && below == null) below = u;
    }
    return above ?? below;
  }

  int _lineCount(int page) {
    final lines = page >= 0 && page < _pages.length ? _pages[page] : null;
    return lines?.boxes.length ?? 0;
  }
}

/// The index of the last of [starts] at or before [at] (0 when it is before
/// them all).
int _index(List<int> starts, int at) {
  var lo = 0, hi = starts.length - 1;
  if (hi < 0) return 0;
  while (lo < hi) {
    final mid = (lo + hi + 1) >> 1;
    if (starts[mid] <= at) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  return lo;
}

/// A sentence's place: from [fromLine] on [fromPage] to [toLine] on
/// [toPage] (a sentence over a page break ends on the next page).
class _Range {
  const _Range(this.fromPage, this.fromLine, this.toPage, this.toLine);

  final int fromPage;
  final int fromLine;
  final int toPage;
  final int toLine;
}

/// A page's lines as the extractor wrote them, and their boxes in points.
class _PageLines {
  const _PageLines(this.texts, this.boxes);

  final List<String> texts;
  final List<Rect> boxes;
}

/// What line wrapping adds and a match ignores: whitespace, soft hyphens
/// and the hyphens a word was broken at (so "exam-\nple" meets "example").
bool _skipped(int c) =>
    c == 0x20 ||
    (c >= 0x09 && c <= 0x0D) ||
    c == 0x85 ||
    c == 0xA0 ||
    (c >= 0x2000 && c <= 0x200A) ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0x202F ||
    c == 0x205F ||
    c == 0x3000 ||
    c == 0xAD ||
    c == 0x2010 ||
    c == 0x2011 ||
    c == 0x2D;

String _normalise(String text) {
  final out = StringBuffer();
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (_skipped(c)) continue;
    out.writeCharCode(c);
  }
  return out.toString();
}
