import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:webview_flutter/webview_flutter.dart';

import 'article.dart' show ArticleProblem;
import 'library_store.dart';
import 'shared_text.dart';
import 'theme.dart';
import 'ui.dart';

/// A browser of the app's own, so a page read on the phone can be kept
/// without leaving for the phone's browser and sharing it back: long-press a
/// link, a passage, or the page itself, and put it in the 收藏 (the Articles
/// shelf), ready to read aloud.
///
/// It opens at the address last given (m.huxiu.com the first time); the
/// address bar goes anywhere, and what is typed there is where it opens next
/// time.
class WebBrowserScreen extends StatefulWidget {
  const WebBrowserScreen({super.key, required this.store});

  final LibraryStore store;

  static const firstAddress = 'https://m.huxiu.com/';

  @override
  State<WebBrowserScreen> createState() => _WebBrowserScreenState();
}

class _WebBrowserScreenState extends State<WebBrowserScreen> {
  final _address = TextEditingController();
  final _focus = FocusNode();

  WebViewController? _web;
  bool _canGoBack = false;
  bool _loading = true;
  double _progress = 0;
  String? _error;

  /// Where the browser opens next time.
  String _home = WebBrowserScreen.firstAddress;

  /// A long press seen twice (the selection timer and the platform's menu)
  /// opens one sheet, not two.
  String _lastKept = '';
  DateTime _lastKeptAt = DateTime.fromMillisecondsSinceEpoch(0);

  File get _settings => File('${widget.store.root.path}/browser.json');

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      final raw = jsonDecode(await _settings.readAsString());
      if (raw is Map && raw['home'] is String) {
        final home = (raw['home'] as String).trim();
        if (home.isNotEmpty) _home = home;
      }
    } on Object {
      // The first address stands.
    }
    if (!mounted) return;
    final web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Skin.paletteOf(context).daySheet)
      ..addJavaScriptChannel(
        'DglwqSave',
        onMessageReceived: (m) => unawaited(_kept(m.message)),
      )
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (url) {
            if (!mounted) return;
            setState(() {
              _loading = true;
              _progress = 0;
              _error = null;
            });
            _showAddress(url);
          },
          onProgress: (at) {
            if (!mounted) return;
            setState(() {
              _progress = at / 100;
              if (at >= 100) _loading = false;
            });
          },
          onPageFinished: (url) {
            if (!mounted) return;
            setState(() => _loading = false);
            _showAddress(url);
            unawaited(_wire());
            unawaited(_refreshHistory());
          },
          onUrlChange: (change) {
            if (change.url != null) _showAddress(change.url!);
          },
          onWebResourceError: (e) {
            if (e.isForMainFrame == true && mounted) {
              setState(() {
                _loading = false;
                _error = '这个页面打不开：${e.description}';
              });
            }
          },
        ),
      );
    setState(() {
      _web = web;
      _address.text = _home;
    });
    await web.loadRequest(Uri.parse(_home));
  }

  /// The address shows what the page is, unless it is being typed in.
  void _showAddress(String url) {
    if (_focus.hasFocus) return;
    if (url.isEmpty || url == 'about:blank') return;
    if (_address.text == url) return;
    _address.value = TextEditingValue(
      text: url,
      selection: TextSelection.collapsed(offset: url.length),
    );
  }

  Future<void> _refreshHistory() async {
    final web = _web;
    if (web == null) return;
    final back = await web.canGoBack();
    if (mounted && back != _canGoBack) setState(() => _canGoBack = back);
  }

  /// Open [raw] (an address typed or made linkable), and remember it as
  /// where the browser opens next time.
  Future<void> _go(String raw) async {
    var text = raw.trim();
    if (text.isEmpty) return;
    // Type "example.com" and it is a web address, as a browser would read.
    if (!text.contains('://') && !text.startsWith('about:')) {
      text = 'https://$text';
    }
    final uri = Uri.tryParse(text);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      showSnack(context, '这个地址打不开：$raw');
      return;
    }
    _focus.unfocus();
    _home = uri.toString();
    unawaited(_keepHome());
    setState(() => _loading = true);
    await _web?.loadRequest(uri);
  }

  Future<void> _keepHome() async {
    try {
      await _settings.writeAsString(jsonEncode({'home': _home}), flush: true);
    } on Object {
      // It opens at the first address next time; the reading is unaffected.
    }
  }

  // ------------------------------------------------------------ keeping

  /// The page is told to say when a finger rests on a link or a passage and
  /// what it is on: the rest of the work is here, where the reading is.
  static const _restingScript = r'''
(function () {
  if (window.__dglwqKeep) return;
  window.__dglwqKeep = true;
  var timer = null, sx = 0, sy = 0;
  var lastSelection = '';
  function selection() {
    try {
      var s = window.getSelection ? String(window.getSelection().toString()) : '';
      // Paragraph breaks count: a passage kept keeps its lines.
      return s.replace(/\u00a0/g, ' ').replace(/\r/g, '').trim();
    } catch (e) { return ''; }
  }
  document.addEventListener('selectionchange', function () {
    var s = selection();
    if (s) lastSelection = s;
  });
  function offer(x, y) {
    var el = document.elementFromPoint(x, y);
    var a = el && el.closest ? el.closest('a[href]') : null;
    var href = a ? a.href : '';
    var text = selection() || lastSelection;
    if (!href && !text) return;
    DglwqSave.postMessage(JSON.stringify({link: href, text: text}));
    lastSelection = '';
  }
  document.addEventListener('touchstart', function (e) {
    if (e.touches.length !== 1) return;
    var t = e.touches[0];
    sx = t.clientX; sy = t.clientY;
    if (timer) { clearTimeout(timer); timer = null; }
    timer = setTimeout(function () { timer = null; offer(sx, sy); }, 720);
  }, {passive: true});
  document.addEventListener('touchmove', function (e) {
    if (!timer) return;
    var t = e.touches[0];
    if (Math.abs(t.clientX - sx) > 14 || Math.abs(t.clientY - sy) > 14) {
      clearTimeout(timer); timer = null;
    }
  }, {passive: true});
  document.addEventListener('touchend', function () {
    if (timer) { clearTimeout(timer); timer = null; }
  }, {passive: true});
  document.addEventListener('contextmenu', function (e) {
    var a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
    var text = selection();
    if (!a && !text) return;
    DglwqSave.postMessage(JSON.stringify({link: a ? a.href : '', text: text}));
  });
})();
''';

  Future<void> _wire() async {
    try {
      await _web?.runJavaScript(_restingScript);
    } on Object {
      // The next page tries again.
    }
  }

  Future<void> _kept(String raw) async {
    Map<String, Object?> message;
    try {
      message = Map<String, Object?>.from(jsonDecode(raw) as Map);
    } on Object {
      return;
    }
    final link = (message['link'] ?? '').toString().trim();
    final text = (message['text'] ?? '').toString().trim();
    if (link.isEmpty && text.isEmpty) return;
    final now = DateTime.now();
    final key = '$link\n${text.hashCode}';
    if (key == _lastKept && now.difference(_lastKeptAt) < const Duration(seconds: 2)) {
      return;
    }
    _lastKept = key;
    _lastKeptAt = now;
    if (!mounted) return;
    if (link.isNotEmpty) {
      // A long-pressed link is kept at once: its address is shown as it
      // goes in, with no sheet to answer.
      await _save(link, shown: '收藏链接：${_short(link)}');
      return;
    }
    await _offer(text);
  }

  /// The page being shown, kept in one tap from the star beside the address.
  Future<void> _keepPage() async {
    final web = _web;
    final url = web == null ? _home : (await web.currentUrl()) ?? _home;
    if (!mounted) return;
    await _save(url, shown: '收藏这一页：${_short(url)}');
  }

  Future<void> _offer(String text) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      sheetAnimationStyle: sheetMotion(context),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SheetHeader('放入收藏', subtitle: '收藏的文字会出现在「文章」里，可以直接朗读。'),
            SheetAction(
              icon: Icons.format_quote_rounded,
              label: '收藏这段文字',
              detail: _short(text),
              onTap: () => Navigator.pop(ctx, text),
            ),
            SheetAction(
              icon: Icons.copy_rounded,
              label: '复制这段文字',
              onTap: () => Navigator.pop(ctx, '\u0000copy'),
            ),
            const SizedBox(height: Gap.s),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    if (choice == '\u0000copy') {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) showSnack(context, '文字已复制。');
      return;
    }
    await _save(choice);
  }

  Future<void> _save(String what, {String? shown}) async {
    showSnack(context, shown ?? '正在放入收藏…');
    try {
      final got = await readShared(widget.store, what, keepAsArticle: true);
      if (!mounted) return;
      switch (got) {
        case SharedBook(:final entry, :final existing):
          showSnack(
            context,
            existing ? '这篇文章已经在收藏里：${entry.title}' : '已放入收藏：${entry.title}',
          );
        case SharedFile(:final file):
          final entry = await widget.store.importFile(file);
          if (mounted) showSnack(context, '已放入收藏：${entry.title}');
      }
    } on ArticleProblem catch (e) {
      if (mounted) showSnack(context, e.message, long: true);
    } on Object catch (e) {
      if (mounted) showSnack(context, '没能放入收藏：$e', long: true);
    }
  }

  static String _short(String text) {
    final flat = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return flat.length <= 90 ? flat : '${flat.substring(0, 90)}…';
  }

  // --------------------------------------------------------------- page

  @override
  void dispose() {
    _address.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final web = _web;
    final palette = Skin.paletteOf(context);
    return DecoratedBox(
      decoration: Skin.groundDecoration(context),
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.m, Gap.s, Gap.m, Gap.s),
              child: Row(
                children: [
                  RoundButton(
                    icon: Icons.menu_rounded,
                    tooltip: '菜单',
                    size: 42,
                    onTap: () => Scaffold.maybeOf(context)?.openDrawer(),
                  ),
                  const SizedBox(width: Gap.s),
                  if (_canGoBack)
                    _PageButton(
                      icon: Icons.chevron_left_rounded,
                      tooltip: '上一页',
                      onTap: () async {
                        await _web?.goBack();
                        await _refreshHistory();
                      },
                    ),
                  Expanded(
                    child: Container(
                      height: 42,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: palette.dayBar,
                        borderRadius: BorderRadius.circular(21),
                        border: Border.all(color: Skin.outlineOn(context)),
                      ),
                      child: Center(
                        child: TextField(
                          controller: _address,
                          focusNode: _focus,
                          keyboardType: TextInputType.url,
                          textInputAction: TextInputAction.go,
                          maxLines: 1,
                          style: Skin.ui(size: 13, color: Skin.inkOn(context)),
                          decoration: const InputDecoration(
                            // One frame: the bar's own. The theme's filled
                            // field and its focus border would draw a second
                            // inside it, and cut the words to fit.
                            isDense: true,
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            contentPadding: EdgeInsets.zero,
                            hintText: '输入网址',
                          ),
                          textAlignVertical: TextAlignVertical.center,
                          onSubmitted: _go,
                          onTap: () {
                            // A tap puts the whole address in hand, as a
                            // browser's bar does.
                            _address.selection = TextSelection(
                              baseOffset: 0,
                              extentOffset: _address.text.length,
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: Gap.s),
                  _PageButton(
                    icon: _loading
                        ? Icons.close_rounded
                        : Icons.refresh_rounded,
                    tooltip: _loading ? '停止' : '刷新',
                    onTap: () {
                      if (_loading) {
                        unawaited(_web?.runJavaScript('window.stop()'));
                        setState(() => _loading = false);
                      } else {
                        unawaited(_web?.reload());
                      }
                    },
                  ),
                  _PageButton(
                    icon: Icons.arrow_forward_rounded,
                    tooltip: '前往',
                    onTap: () => _go(_address.text),
                  ),
                  // The page itself, kept in one tap (the address bar has no
                  // room for a long press of nothing in particular).
                  _PageButton(
                    icon: Icons.star_border_rounded,
                    tooltip: '收藏这一页',
                    onTap: () => unawaited(_keepPage()),
                  ),
                ],
              ),
            ),
            // How far the page has come.
            SizedBox(
              height: 2,
              child: _loading && _progress > 0 && _progress < 1
                  ? LinearProgressIndicator(
                      value: _progress,
                      minHeight: 2,
                      color: palette.accent,
                      backgroundColor: Colors.transparent,
                    )
                  : null,
            ),
            Expanded(
              child: web == null
                  ? const Center(child: CircularProgressIndicator())
                  : Stack(
                      children: [
                        WebViewWidget(controller: web),
                        if (_error != null)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 16,
                            child: Center(
                              child: Container(
                                margin: const EdgeInsets.symmetric(
                                  horizontal: Gap.l,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: Gap.l,
                                  vertical: Gap.m,
                                ),
                                decoration: BoxDecoration(
                                  color: Skin.paletteOf(context).dayBar,
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: Skin.outlineOn(context),
                                  ),
                                ),
                                child: Text(
                                  _error!,
                                  textAlign: TextAlign.center,
                                  style: Skin.label(context, size: 12),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
            ),
            // A hint at the foot, small, so the long press is known about.
            Padding(
              padding: const EdgeInsets.fromLTRB(Gap.l, Gap.s, Gap.l, Gap.s),
              child: Text(
                '点右上角 ★ 收藏这一页；长按链接直接收藏，长按选中的文字也可以。',
                textAlign: TextAlign.center,
                style: Skin.label(
                  context,
                  size: 11,
                  color: Skin.inkFaintOn(context),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A round icon button the size of the address bar.
class _PageButton extends StatelessWidget {
  const _PageButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: tooltip,
    child: IconButton(
      icon: Icon(icon, size: 21),
      color: Skin.inkSoftOn(context),
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      onPressed: onTap,
    ),
  );
}
