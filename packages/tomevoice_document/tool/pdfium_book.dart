// Reads a PDF with PDFium and makes the book formats/pdf.dart makes of it,
// printing the text to look at the reading order. Compare with
// tool/pdf_from_json.dart, which does the same for a PDFBox extraction.
//
//   TV_PDFIUM_LIB=/path/to/libpdfium.so dart run tool/pdfium_book.dart book.pdf [blocks] [images-dir]
// ignore_for_file: avoid_print
import 'dart:io';

import 'package:tomevoice_document/tomevoice_document.dart';

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: dart run tool/pdfium_book.dart book.pdf [blocks] [images-dir]');
    exit(2);
  }
  final limit = args.length > 1 ? int.parse(args[1]) : 40;
  final imagesDir = args.length > 2 ? args[2] : null;
  final sw = Stopwatch()..start();
  final out = extractPdfium(args[0], imagesDir: imagesDir);
  final read = sw.elapsedMilliseconds;
  final book = ingestPdfText(
    id: 'x',
    pages: out.pages,
    outline: [for (final b in out.bookmarks) (title: b.title, page: b.page)],
    layout: out.layout,
    raised: out.raised,
    runs: out.runs,
    images: pdfImagesFromPlatform(out.images),
    title: out.title,
    author: out.author,
    filename: args[0].split('/').last,
  );
  print('read: $read ms  book: ${sw.elapsedMilliseconds - read} ms');
  print('title: ${book.metadata.title}');
  print('sections: ${book.sections.length}  words: ${book.wordCount}');
  var shown = 0;
  for (final s in book.sections) {
    print('\n## ${s.displayTitle}');
    for (final b in s.blocks) {
      if (b.isImage) {
        print('[[image ${b.image} ${b.imageWidth}x${b.imageHeight}]]');
        continue;
      }
      if (b.text.isEmpty) continue;
      if (shown >= limit) continue;
      shown++;
      final t = b.text.replaceAll('\n', ' ');
      print('[${b.role.name}] ${t.length > 160 ? '${t.substring(0, 160)}…' : t}');
    }
  }
}
