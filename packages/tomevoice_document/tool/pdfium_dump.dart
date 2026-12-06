// Dumps what the PDFium reader makes of a PDF: each page's lines, where they
// sit, and the pictures kept. Run with
//   TV_PDFIUM_LIB=/path/to/libpdfium.so dart run tool/pdfium_dump.dart book.pdf
// ignore_for_file: avoid_print
import 'package:tomevoice_document/src/formats/pdfium.dart';

void main(List<String> args) {
  final path = args.first;
  final images = args.length > 1 ? args[1] : null;
  final sw = Stopwatch()..start();
  final out = extractPdfium(path, imagesDir: images);
  sw.stop();
  print('pages: ${out.pageCount}  (${sw.elapsedMilliseconds} ms)');
  print('title: ${out.title}  author: ${out.author}');
  print('bookmarks: ${out.bookmarks.take(8).toList()}');
  print('images: ${out.images.length}');
  for (final image in out.images) {
    print('  $image');
  }
  for (var p = 0; p < out.pageCount; p++) {
    final layout = out.layout[p];
    final runs = out.runs[p];
    final lines = out.pages[p].split('\n');
    print('=== page ${p + 1}: ${lines.length} lines');
    var runAt = 0;
    var line = 0;
    for (final text in lines) {
      if (text.isEmpty) continue;
      final mark = text.startsWith('\u2029') ? '¶' : ' ';
      final body = text.startsWith('\u2029') ? text.substring(1) : text;
      final at = line * 5;
      final count = runAt < runs.length ? runs[runAt] : 0;
      final words = <String>[];
      var r = runAt + 1;
      for (var i = 0; i < count; i++, r += 4) {
        words.add('[${runs[r]},${runs[r + 1]},${runs[r + 2]},${runs[r + 3]}]');
      }
      runAt = r;
      if (at + 4 < layout.length) {
        print('$mark ${layout[at]},${layout[at + 1]},${layout[at + 2]},${layout[at + 3] / 10} '
            '| $body | ${words.join(' ')}');
      } else {
        print('$mark ??? | $body');
      }
      line++;
    }
  }
}
