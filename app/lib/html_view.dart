import 'dart:async';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// An HTML book as the page it was: its pictures, tables, colours and
/// layout, scrolled as any web page is, while the voice reads the words the
/// reading view lays out. A document the reader imported from their own
/// phone, so its scripts run as they would in a browser (a frame a page
/// draws, say); it never leaves the phone.
class HtmlOriginalView extends StatefulWidget {
  const HtmlOriginalView({super.key, required this.path, required this.dark, required this.background});

  /// The book's own file, on the phone.
  final String path;

  /// The page's light: dark pages are told, so a page with no colours of
  /// its own is not white behind white ink.
  final bool dark;

  /// The paper the page sits on, seen where the page itself has none.
  final Color background;

  @override
  State<HtmlOriginalView> createState() => _HtmlOriginalViewState();
}

class _HtmlOriginalViewState extends State<HtmlOriginalView> {
  WebViewController? _web;
  bool _failed = false;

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
      _open();
    } else if (old.dark != widget.dark) {
      _tone();
    }
  }

  void _open() {
    final web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(widget.background)
      ..setNavigationDelegate(NavigationDelegate(
        onPageFinished: (_) => _tone(),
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
    final paper = widget.dark ? '#141416' : '#F6F1E7';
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
