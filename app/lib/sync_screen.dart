import 'dart:async';

import 'package:flutter/material.dart';

import 'kosync.dart';
import 'library_store.dart';
import 'prefs.dart';
import 'secrets.dart';
import 'sync.dart';
import 'theme.dart';
import 'ui.dart';

/// Settings > Sync: a WebDAV folder of the reader's own, and KOReader's
/// sync server. Both off until set up here.
class SyncScreen extends StatefulWidget {
  const SyncScreen({super.key, required this.store});

  final LibraryStore store;

  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> {
  ListeningPrefs get _prefs => ListeningPrefs.loaded ?? ListeningPrefs.memory;

  late final _davUrl = TextEditingController(text: _prefs.webdavUrl ?? '');
  late final _davUser = TextEditingController(text: _prefs.webdavUser ?? '');
  final _davPassword = TextEditingController();
  late final _koUrl = TextEditingController(text: _prefs.kosyncUrl ?? '');
  late final _koUser = TextEditingController(text: _prefs.kosyncUser ?? '');
  final _koPassword = TextEditingController();
  bool _koKeyKept = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(Secrets.of(widget.store.root).then((s) {
      if (!mounted) return;
      setState(() {
        _davPassword.text = s['webdav'] ?? '';
        _koKeyKept = (s['kosync'] ?? '').isNotEmpty;
      });
    }));
  }

  @override
  void dispose() {
    for (final c in [_davUrl, _davUser, _davPassword, _koUrl, _koUser, _koPassword]) {
      c.dispose();
    }
    super.dispose();
  }

  /// [raw] as a web address, or null with a message said. https:// when
  /// it names no scheme; one typed as plain http:// out on the internet
  /// only once the reader has been told what that sends, and agreed.
  Future<String?> _address(String raw) async {
    final url = withScheme(raw);
    if (url.isEmpty) {
      showSnack(context, '请先填写服务器地址。');
      return null;
    }
    final uri = Uri.tryParse(url);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https')) || uri.host.isEmpty) {
      showSnack(context, '这不是一个网址。');
      return null;
    }
    if (await passwordMayGo(url, agreed: _prefs.plainHttpOk)) return url;
    if (!mounted) return null;
    final ok = await confirm(
      context,
      title: '以不加密方式发送密码？',
      body: '这个地址以 http:// 开头，而不是 https://。你的密码以及同步的位置和摘录'
          '都会以明文穿过互联网，路上任何人都能读到。如果服务器支持，请用 https://。',
      action: '仍然使用 http',
    );
    if (!ok) return null;
    _prefs.plainHttpOk.add(url);
    return url;
  }

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await work();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _syncNow() => _run(() async {
        final r = await BookSync.instance.syncNow(store: widget.store);
        if (!mounted) return;
        showSnack(
          context,
          r.problem ??
              (r.sent + r.taken == 0
                  ? '内容本来就完全一致。'
                  : '已同步：取回 ${r.taken} 处，送出 ${r.sent} 处。'),
          long: r.problem != null,
        );
      });

  Future<void> _setWebDav(bool on) => _run(() async {
        if (!on) {
          _prefs.webdavOn = false;
          _prefs.save();
          return;
        }
        final url = await _address(_davUrl.text);
        if (url == null || !mounted) return;
        _prefs
          ..webdavOn = true
          ..webdavUrl = url
          ..webdavUser = _davUser.text.trim().isEmpty ? null : _davUser.text.trim();
        _prefs.save();
        _davUrl.text = url;
        await (await Secrets.of(widget.store.root)).set('webdav', _davPassword.text);
        final r = await BookSync.instance.syncNow(store: widget.store);
        if (!mounted) return;
        showSnack(context, r.problem ?? '同步已开启：阅读位置、摘录和阅读时间会发到你的服务器。', long: true);
      });

  /// Sign in to KOReader's server, making the account first if [create].
  Future<void> _kosyncSignIn({bool create = false}) => _run(() async {
        final url = await _address(_koUrl.text);
        final user = _koUser.text.trim();
        if (url == null || !mounted) return;
        if (user.isEmpty || (_koPassword.text.isEmpty && !_koKeyKept)) {
          showSnack(context, '请填写用户名和密码。');
          return;
        }
        final secrets = await Secrets.of(widget.store.root);
        final key = _koPassword.text.isEmpty ? secrets['kosync']! : koreaderKey(_koPassword.text);
        final client = KosyncClient(Uri.parse(url), user: user, key: key);
        try {
          if (create && !await client.register()) {
            if (mounted) showSnack(context, '这个用户名已被占用。如果是你的，请直接登录。');
            return;
          }
          await client.authorize();
          await secrets.set('kosync', key);
          _prefs
            ..kosyncOn = true
            ..kosyncUrl = url
            ..kosyncUser = user;
          _prefs.save();
          _koKeyKept = true;
          _koPassword.clear();
          final r = await BookSync.instance.syncNow(store: widget.store);
          if (mounted) showSnack(context, r.problem ?? '已登录。书中用 KOReader 读到的位置会同步过来。', long: true);
        } on Object catch (e) {
          if (mounted) showSnack(context, e is KosyncAuthException ? e.message : '连不上服务器：$e', long: true);
        } finally {
          client.close();
        }
      });

  @override
  Widget build(BuildContext context) => Scaffold(
        body: DecoratedBox(
          decoration: Skin.groundDecoration(context),
          child: SafeArea(
            bottom: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ScreenTopBar(title: '同步', onBack: () => Navigator.of(context).maybePop()),
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.fromLTRB(
                        Gap.page, 0, Gap.page, Gap.xxl + MediaQuery.viewPaddingOf(context).bottom),
                    children: [
                      Text(
                        '除非在此设置，否则关闭。阅读位置、摘录、书签和阅读时间只会发往'
                        '你指定的服务器，不会发到别处；书本身从不上传。私密书架上的书'
                        '只在打开私密书架时才会同步。',
                        style: Skin.ui(size: 14, weight: FontWeight.w400, color: Skin.inkSoftOn(context))
                            .copyWith(height: 1.45),
                      ),
                      const SizedBox(height: Gap.l),
                      _card(context, '你自己的服务器（WebDAV）', [
                        Text(
                          'Nextcloud、NAS 或任意 WebDAV 服务器上的文件夹。读给我看 会把它的文件保存在'
                          '那里一个叫 读给我看 的文件夹里。',
                          style: Skin.ui(size: 13.5, weight: FontWeight.w400, color: Skin.inkFaintOn(context))
                              .copyWith(height: 1.45),
                        ),
                        const SizedBox(height: Gap.l),
                        FormFields(children: [
                          TextField(
                            controller: _davUrl,
                            keyboardType: TextInputType.url,
                            autocorrect: false,
                            decoration: const InputDecoration(
                              labelText: 'WebDAV 地址',
                              hintText: 'https://cloud.example.org/remote.php/dav/files/me/',
                            ),
                          ),
                          TextField(
                            controller: _davUser,
                            autocorrect: false,
                            decoration: const InputDecoration(labelText: '用户名'),
                          ),
                          TextField(
                            controller: _davPassword,
                            obscureText: true,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: const InputDecoration(labelText: '密码'),
                          ),
                        ]),
                        const SizedBox(height: Gap.m),
                        SwitchRow(
                          title: '通过此服务器同步',
                          value: _prefs.webdavOn,
                          padding: EdgeInsets.zero,
                          onChanged: _busy ? (_) {} : (v) => unawaited(_setWebDav(v)),
                        ),
                      ]),
                      _card(context, 'KOReader 同步', [
                        Text(
                          '通过 KOReader 的同步服务器同步阅读位置。'
                          '对两边是同一个文件的 EPUB 和 PDF 有效。',
                          style: Skin.ui(size: 13.5, weight: FontWeight.w400, color: Skin.inkFaintOn(context))
                              .copyWith(height: 1.45),
                        ),
                        const SizedBox(height: Gap.l),
                        FormFields(children: [
                          TextField(
                            controller: _koUrl,
                            keyboardType: TextInputType.url,
                            autocorrect: false,
                            decoration:
                                const InputDecoration(labelText: '服务器', hintText: 'https://sync.example.org'),
                          ),
                          TextField(
                            controller: _koUser,
                            autocorrect: false,
                            decoration: const InputDecoration(labelText: '用户名'),
                          ),
                          TextField(
                            controller: _koPassword,
                            obscureText: true,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: InputDecoration(
                              labelText: '密码',
                              hintText: _koKeyKept ? '已保存（输入可更改）' : null,
                            ),
                          ),
                        ]),
                        const SizedBox(height: Gap.l),
                        Wrap(
                          spacing: Gap.s,
                          runSpacing: Gap.s,
                          children: [
                            FilledButton(
                              onPressed: _busy ? null : () => unawaited(_kosyncSignIn()),
                              child: const Text('登录'),
                            ),
                            OutlinedButton(
                              onPressed: _busy ? null : () => unawaited(_kosyncSignIn(create: true)),
                              child: const Text('创建账号'),
                            ),
                          ],
                        ),
                        if (_prefs.kosyncOn)
                          SwitchRow(
                            title: '与 KOReader 同步',
                            value: true,
                            padding: EdgeInsets.zero,
                            onChanged: (v) {
                              setState(() => _prefs.kosyncOn = v);
                              _prefs.save();
                            },
                          ),
                      ]),
                      const SizedBox(height: Gap.s),
                      ValueListenableBuilder(
                        valueListenable: BookSync.instance.status,
                        builder: (context, s, _) => Text(
                          s.problem ??
                              (s.at == null
                                  ? (BookSync.on ? '读给我看 打开后还没同步过。' : '同步已关闭。')
                                  : '上次同步：${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(s.at!))}。'),
                          style: Skin.ui(
                            size: 13.5,
                            weight: s.problem == null ? FontWeight.w400 : FontWeight.w600,
                            color: s.problem == null ? Skin.inkFaintOn(context) : Skin.inkOn(context),
                          ),
                        ),
                      ),
                      if (BookSync.on) ...[
                        const SizedBox(height: Gap.s),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : () => unawaited(_syncNow()),
                          icon: const Icon(Icons.sync_rounded),
                          label: const Text('立即同步'),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _card(BuildContext context, String title, List<Widget> children) => Padding(
        padding: const EdgeInsets.only(bottom: Gap.l),
        child: Container(
          padding: const EdgeInsets.all(Gap.l),
          decoration: BoxDecoration(
            color: Skin.capsuleOn(context),
            borderRadius: BorderRadius.circular(Radii.card),
            border: Border.all(color: Skin.outlineOn(context)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(title, style: Skin.title(context, size: 19)),
              const SizedBox(height: Gap.s),
              ...children,
            ],
          ),
        ),
      );
}
