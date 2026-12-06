/// Which engine reads a PDF's words: the phone's PDFBox (方案一), PDFium
/// (方案二), or both — each book of its own, the two standing side by side on
/// the shelf.
enum PdfEngine {
  pdfbox('方案一', '手机自带的 PDFBox', '慢一些，中文断行准，扫描页由它认出'),
  pdfium('方案二', 'PDFium 引擎', 'Chrome 的 PDF 引擎，文字与坐标更贴近原页'),
  both('两个都转', '两种引擎各转一本', '同一个 PDF 得到两本，书名分别标注方案一、方案二');

  const PdfEngine(this.label, this.engineName, this.note);

  /// The short name the setting shows: 方案一, 方案二, 两个都转.
  final String label;

  /// What the engine is, for the setting's explanation.
  final String engineName;

  final String note;

  /// The mark a book made this way carries after its title.
  String get titleTag => switch (this) {
        PdfEngine.pdfbox => '（方案一）',
        PdfEngine.pdfium => '（方案二）',
        PdfEngine.both => '',
      };

  /// The suffix a PDFium book's id carries, so that the same file read both
  /// ways makes two books rather than one written over the other.
  static const String pdfiumIdSuffix = '-p2';
}
