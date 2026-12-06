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
}

const _noLibrary =
    'no PDFium library here: set TV_PDFIUM_LIB or ship libpdfium.so';

String _text(Book book) => [
      for (final s in book.sections)
        for (final b in s.blocks) b.text,
    ].join('\n');
