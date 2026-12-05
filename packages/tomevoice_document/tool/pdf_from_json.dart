// ignore_for_file: avoid_print
//
// Reads what Extract.java took from a PDF and makes the book formats/pdf.dart
// makes of it, printing the text to look at the reading order.
//
//   dart run tool/pdf_from_json.dart out.json [blocks]
import 'dart:convert';
import 'dart:io';

import 'package:tomevoice_document/tomevoice_document.dart';

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln('usage: dart run tool/pdf_from_json.dart out.json [blocks]');
    exit(2);
  }
  final raw = jsonDecode(File(args[0]).readAsStringSync()) as Map<String, Object?>;
  final limit = args.length > 1 ? int.parse(args[1]) : 40;
  final book = ingestPdfText(
    id: 'x',
    pages: (raw['text'] as String? ?? '').split(String.fromCharCode(0x0C)),
    layout: pdfLayoutFromPlatform(raw['layout']),
    runs: pdfRunsFromPlatform(raw['runs']),
    images: pdfImagesFromPlatform(raw['images']),
  );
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
