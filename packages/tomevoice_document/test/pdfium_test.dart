import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tomevoice_document/tomevoice_document.dart';

/// A one-page PDF of [text] in Helvetica, built here so the test needs no
/// fixture and no PDF library of its own.
Uint8List _pdf(List<String> lines) {
  final content = 'BT /F1 12 Tf 40 160 Td 14 TL\n'
      '${lines.map((l) => '($l) Tj T*').join('\n')}\nET\n';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] '
        '/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    '<< /Length ${content.length} >>\nstream\n${content}endstream',
  ];
  final out = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(out.length);
    out.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = out.length;
  out.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final at in offsets) {
    out.write('${at.toString().padLeft(10, '0')} 00000 n \n');
  }
  out.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
      'startxref\n$xref\n%%EOF\n');
  return Uint8List.fromList(out.toString().codeUnits);
}

/// A one-page PDF of a vector diagram (a filled rectangle) with small legend
/// numbers just outside its left and right edges, and body text below. The
/// numbers must survive into the cut picture: they name the parts the leader
/// lines point at. Built here so the test needs no fixture or PDF library.
Uint8List _diagramWithLegendNumbers() {
  // A rectangle from (100, 60) to (200, 160) drawn as a path.
  final rect = '0.2 0.4 0.8 rg 100 60 100 100 re f\n';
  // Legend numbers in 8pt type (small, so they read as labels), one just left
  // of the rectangle's edge and one just right. Body prose in 12pt below.
  final content = '$rect'
      'BT /F1 8 Tf 1 0 0 1 92 108 Tm (1) Tj ET\n'
      'BT /F1 8 Tf 1 0 0 1 204 108 Tm (2) Tj ET\n'
      'BT /F1 12 Tf 40 40 Td (A paragraph under the diagram.) Tj ET\n';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] '
        '/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    '<< /Length ${content.length} >>\nstream\n${content}endstream',
  ];
  final out = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(out.length);
    out.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = out.length;
  out.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final at in offsets) {
    out.write('${at.toString().padLeft(10, '0')} 00000 n \n');
  }
  out.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
      'startxref\n$xref\n%%EOF\n');
  return Uint8List.fromList(out.toString().codeUnits);
}

void main() {
  final available = pdfiumAvailable;
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('pdfium_test');
    path = '${dir.path}/one.pdf';
    File(path).writeAsBytesSync(_pdf(const [
      'A page of prose for the reader to find and say,',
      'set in one column down the middle of the sheet,',
      'with nothing else upon it but these three lines.',
    ]));
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('reads a page the way the book format takes it', () {
    final out = extractPdfium(path, imagesDir: '${dir.path}/img');
    expect(out.pageCount, 1);
    expect(out.pages.first, contains('A page of prose'));
    // Five numbers a line: x, baseline y, width, size in tenths, length.
    expect(out.layout.first.length % 5, 0);
    expect(out.layout.first.length ~/ 5, 3);

    final book = bookFromPdfText(
      id: 'one',
      pages: out.pages,
      layout: out.layout,
      runs: out.runs,
      raised: out.raised,
      title: out.title,
    );
    expect(book.sections, isNotEmpty);
    expect(_text(book), contains('set in one column down the middle'));
  }, skip: available ? null : _noLibrary);

  test('the library reports whether it can be loaded at all', () {
    expect(extractPdfium, isNotNull);
  }, skip: available ? null : _noLibrary);

  test('keeps legend numbers beside a vector diagram in the cut picture', () {
    File(path).writeAsBytesSync(_diagramWithLegendNumbers());
    final out = extractPdfium(path, imagesDir: '${dir.path}/legend-img');
    final diagram = out.images.where((im) => im['page'] == 0).toList();
    expect(diagram, isNotEmpty);

    // The drawing is (100,60)-(200,160); the labels are at x=92 and x=207.
    // The cut must reach both, or the leader lines name nothing.
    final reachesLeft = diagram.any((im) => (im['x'] as int) <= 93);
    final reachesRight = diagram.any((im) =>
        (im['x'] as int) + (im['w'] as int) >= 206);
    expect(reachesLeft, isTrue,
        reason: 'a number on the left edge was cropped away: $diagram');
    expect(reachesRight, isTrue,
        reason: 'a number on the right edge was cropped away: $diagram');
  }, skip: available ? null : _noLibrary);
}

const _noLibrary =
    'no PDFium library here: set TV_PDFIUM_LIB or ship libpdfium.so';

String _text(Book book) => [
      for (final s in book.sections)
        for (final b in s.blocks) b.text,
    ].join('\n');
