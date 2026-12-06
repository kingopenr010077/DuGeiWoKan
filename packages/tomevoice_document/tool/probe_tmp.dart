import 'package:tomevoice_document/tomevoice_document.dart';
void main(List<String> a){
  final o = extractPdfium(a[0], imagesDir: '/tmp/opencode/probeimg');
  final p = o.pages[1];
  final i = p.indexOf('书可以');
  print(p.substring(i-20, i+10).runes.map((r)=>r.toRadixString(16)).join(' '));
  print(p.substring(i-20, i+10));
}
