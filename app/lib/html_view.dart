import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// An HTML book as the page it was: its pictures, tables, colours and
/// layout, scrolled as any web page is, while the voice reads the words the
/// reading view lays out. A document the reader imported from their own
/// phone, so its scripts run as they would in a browser (a frame a page
/// draws, say); it never leaves the phone.
///
/// [highlight] is the sentence being read: the page is scrolled to it and
/// the words are marked, so the voice and the page stay together.
class HtmlOriginalView extends StatefulWidget {
  const HtmlOriginalView({
    super.key,
    required this.path,
    required this.dark,
    required this.background,
    this.highlight,
    this.onReadFrom,
    this.onToggleBars,
  });

  /// The book's own file, on the phone.
  final String path;

  /// The page's light: dark pages are told, so a page with no colours of
  /// its own is not white behind white ink.
  final bool dark;

  /// The paper the page sits on, seen where the page itself has none.
  final Color background;

  /// The sentence the voice is on, marked and brought into view.
  final String? highlight;

  /// A double tap on the page: the words under the finger, so the voice can
  /// start from the sentence they are in, as on the laid-out text.
  final void Function(String text, int offset)? onReadFrom;

  /// A double tap on the page's edge, where there are no words: the bars
  /// fold away or come back.
  final VoidCallback? onToggleBars;

  @override
  State<HtmlOriginalView> createState() => _HtmlOriginalViewState();
}

/// Finds [highlight] in the page, marks it and scrolls it to the middle.
/// Whitespace is ignored while looking (a page wraps its lines where it
/// likes), and the mark is put where the words are.
const _showScript = r'''
(function (text) {
  try {
    const old = document.getElementById('dglwq-now');
    if (old) {
      const p = old.parentNode;
      while (old.firstChild) p.insertBefore(old.firstChild, old);
      p.removeChild(old);
    }
    if (!text) return;
    const chars = text.replace(/\s+/g, '').slice(0, 40).split('');
    if (!chars.length) return;
    const esc = c => c.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const re = new RegExp(chars.map(esc).join('\\s*'));
    const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, null);
    const nodes = [];
    let full = '', n;
    while ((n = w.nextNode())) {
      if (!n.nodeValue) continue;
      nodes.push({n: n, s: full.length});
      full += n.nodeValue;
    }
    const m = re.exec(full);
    if (!m) return;
    const at = pos => {
      for (let i = nodes.length - 1; i >= 0; i--) {
        if (nodes[i].s <= pos) return {n: nodes[i].n, o: pos - nodes[i].s};
      }
      return null;
    };
    const a = at(m.index), b = at(m.index + m[0].length);
    if (!a || !b) return;
    const range = document.createRange();
    range.setStart(a.n, a.o);
    range.setEnd(b.n, b.o);
    const mark = document.createElement('span');
    mark.id = 'dglwq-now';
    mark.style.cssText = 'background: rgba(255,206,64,.5); border-radius: 2px;' +
        'box-shadow: 0 0 0 2px rgba(255,206,64,.5);';
    let target = null;
    try {
      range.surroundContents(mark);
      target = mark;
    } catch (e) {
      target = a.n.parentElement;
    }
    if (!target) return;
    const r = target.getBoundingClientRect();
    const y = r.top + window.scrollY - (window.innerHeight / 2) + (r.height / 2);
    window.scrollTo({top: Math.max(0, y), behavior: 'smooth'});
  } catch (e) {}
})(HIGHLIGHT);
''';

class _HtmlOriginalViewState extends State<HtmlOriginalView> {
  WebViewController? _web;
  bool _failed = false;

  /// A double tap on the page itself: the browser tells Dart which words
  /// were under the finger (or that the tap was on the edge).
  static const _tapScript = r'''
(function () {
  if (window.__dglwqTap) return;
  window.__dglwqTap = true;
  const blockOf = (el) => {
    while (el && el !== document.body) {
      if (/^(P|DIV|LI|TD|TH|BLOCKQUOTE|PRE|H[1-6]|SECTION|ARTICLE|FIGCAPTION|DD)$/.test(el.nodeName)) return el;
      el = el.parentElement;
    }
    return null;
  };
  document.addEventListener('dblclick', function (e) {
    try {
      // A link or a picture answers its own double tap: it opens, as on
      // the text view.
      if (e.target && e.target.closest &&
          e.target.closest('a, img, video, button, input, select, textarea')) return;
      const el = blockOf(e.target);
      if (!el) { DglwqTap.postMessage('{"bar":true}'); return; }
      const text = el.innerText || el.textContent || '';
      let off = 0;
      const caret = document.caretRangeFromPoint
          ? document.caretRangeFromPoint(e.clientX, e.clientY) : null;
      if (caret) {
        const r = document.createRange();
        r.setStart(el, 0);
        r.setEnd(caret.startContainer, caret.startOffset);
        off = r.toString().replace(/\s+/g, '').length;
      }
      DglwqTap.postMessage(JSON.stringify({t: text, o: off}));
    } catch (err) {
      DglwqTap.postMessage('{"bar":true}');
    }
  }, true);
})();
''';

  /// The sentence the page was last scrolled to, so a rebuild for another
  /// reason does not move it again.
  String? _shown;

  @override
  void initState() {
    super.initState();
    _open();
  }

  @override
  void didUpdateWidget(HtmlOriginalView old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) {
      _failed = false;
      _shown = null;
      _open();
    } else if (old.dark != widget.dark) {
      _tone();
    }
    if (old.highlight != widget.highlight) unawaited(_show(widget.highlight));
  }

  void _open() {
    final web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(widget.background)
      ..addJavaScriptChannel('DglwqTap', onMessageReceived: _onPageTap)
      ..setNavigationDelegate(NavigationDelegate(
        onPageFinished: (_) {
          _tone();
          unawaited(_wire());
          // The page has just been laid out: where the voice is now is
          // known only after it is.
          _shown = null;
          unawaited(_show(widget.highlight));
        },
        onWebResourceError: (e) {
          // A page that will not load at all: said, with the text a tap away.
          if (e.isForMainFrame == true && mounted) setState(() => _failed = true);
        },
      ));
    unawaited(web.loadFile(widget.path));
    setState(() => _web = web);
  }

  /// The page's colours suited to the light it is read in: a page that
  /// names its own colours keeps them; one that leaves them to the browser
  /// gets the paper's.
  Future<void> _tone() async {
    final web = _web;
    if (web == null) return;
    final ink = widget.dark ? '#EDE6D8' : '#1B1A17';
    try {
      await web.runJavaScript('''
        (() => {
          document.documentElement.style.colorScheme = '${widget.dark ? 'dark' : 'light'}';
          document.documentElement.style.background = 'transparent';
          if (!document.getElementById('dglwq-style')) {
            const s = document.createElement('style');
            s.id = 'dglwq-style';
            s.textContent = `
              html, body { background: transparent !important; }
              body { color: $ink; }
              img, video { max-width: 100% !important; height: auto !important; }
              ::-webkit-scrollbar { width: 0; height: 0; }
            `;
            document.head.appendChild(s);
          }
        })();
      ''');
    } on Object {
      // A page that refuses its own tuning still shows as it is.
    }
  }

  /// The page's own taps, for the voice: a double tap on words reads from
  /// there, on the edge folds the bars away.
  Future<void> _wire() async {
    final web = _web;
    if (web == null) return;
    try {
      await web.runJavaScript(_tapScript);
    } on Object {
      // A page that will not take the listener still shows and reads.
    }
  }

  void _onPageTap(JavaScriptMessage message) {
    Object? raw;
    try {
      raw = jsonDecode(message.message);
    } on Object {
      return;
    }
    if (raw is! Map) return;
    if (raw['bar'] == true) {
      widget.onToggleBars?.call();
      return;
    }
    final text = raw['t'];
    if (text is! String || text.trim().isEmpty) return;
    widget.onReadFrom?.call(text, (raw['o'] as num?)?.toInt() ?? 0);
  }

  /// The voice moved to [text]: the page follows it and marks the words.
  Future<void> _show(String? text) async {
    final web = _web;
    final sentence = text?.trim() ?? '';
    if (web == null || _failed || sentence.isEmpty) return;
    if (sentence == _shown) return;
    _shown = sentence;
    final script = _showScript.replaceFirst('HIGHLIGHT', jsonEncode(sentence));
    try {
      await web.runJavaScript(script);
    } on Object {
      // A page that will not be scrolled still reads; the next sentence
      // tries again.
      _shown = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final web = _web;
    if (_failed || web == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Text(
            _failed ? '这个网页原页面打不开。可以切换到文字模式继续阅读和朗读。' : '正在打开原页面…',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
      );
    }
    return WebViewWidget(controller: web);
  }
}
