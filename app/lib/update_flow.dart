import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import 'app_update.dart';
import 'play_update.dart';
import 'speech_service.dart';
import 'theme.dart';
import 'ui.dart';

const _svc = SpeechService();

/// A newer 读给我看: offer to install it. Install downloads the APK for
/// this phone (64- or 32-bit) and opens Android's installer, which asks for
/// one last tap; apps from outside a store cannot skip that. A release
/// without an APK attached opens its page instead.
///
/// With [root], the app is offering it unasked, as it opens: the reader can
/// skip this version, and Later (or tapping beside the dialog) waits a few
/// days before offering it again.
Future<void> offerUpdate(BuildContext context, AppUpdate update, {Directory? root}) async {
  final is64 = await _svc.is64Bit();
  final apk = is64 ? update.apk64 : update.apk32;
  if (!context.mounted) return;
  if (apk == null && root == null) {
    await _svc.openUrl(update.url);
    return;
  }
  final size = update.sizeMb(is64: is64);
  final choice = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(root == null ? '读给我看 ${update.version}' : '有新版本'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${root == null ? '' : '读给我看 ${update.version} 已就绪。'}'
            '${size == null ? '开始下载' : '需要下载 $size MB'}，之后 Android 会让你确认更新。'
            '你的书库和设置都会保留。',
          ),
          const SizedBox(height: Gap.s),
          // Links rather than buttons: four buttons do not fit across a phone.
          Wrap(
            children: [
              TextButton(
                onPressed: () => unawaited(_svc.openUrl(update.url)),
                child: const Text('新版内容'),
              ),
              if (root != null)
                TextButton(onPressed: () => Navigator.pop(ctx, 'skip'), child: const Text('跳过此版本')),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, 'later'), child: const Text('稍后')),
        FilledButton(onPressed: () => Navigator.pop(ctx, 'install'), child: const Text('安装')),
      ],
    ),
  );
  if (root != null) {
    if (choice == 'skip') await AppUpdates.skip(root, update);
    if (choice == null || choice == 'later') await AppUpdates.putOff(root, update);
  }
  if (choice != 'install' || !context.mounted) return;
  if (apk == null) {
    await _svc.openUrl(update.url);
    return;
  }

  final progress = ValueNotifier<double?>(null);
  // What the dialog says before a percentage is known: the mirrors are being
  // timed, then the file is coming.
  final status = ValueNotifier<String?>('正在测量镜像速度…');
  var cancelled = false;
  // Stops the download at once, even while nothing is arriving.
  final stop = Completer<void>();
  // Captured now: the dialog is closed through it even if this screen goes.
  final nav = Navigator.of(context, rootNavigator: true);
  unawaited(showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text('正在下载 ${update.version}'),
        actions: [
          TextButton(
            onPressed: () {
              cancelled = true;
              if (!stop.isCompleted) stop.complete();
            },
            child: const Text('取消'),
          ),
        ],
        content: ValueListenableBuilder<double?>(
          valueListenable: progress,
          builder: (_, v, __) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LinearProgressIndicator(value: v, color: Skin.accentMarkOf(context)),
              const SizedBox(height: Gap.m),
              ValueListenableBuilder<String?>(
                valueListenable: status,
                builder: (_, line, __) => Text(v == null ? (line ?? '正在开始…') : '${(v * 100).round()}%'),
              ),
            ],
          ),
        ),
      ),
    ),
  ));
  String? file;
  String? failed;
  try {
    file = await _download(apk, '读给我看-${update.version}.apk', progress, status, stop);
  } on Object {
    failed = cancelled ? null : '下载没有完成：三个镜像和 GitHub 都没有连上。请换一个镜像，或稍后再试。';
  }
  nav.pop();
  progress.dispose();
  status.dispose();
  if (!context.mounted) return;
  if (file == null) {
    if (cancelled) return;
    showSnack(context, failed ?? '下载没有完成。', long: true);
    return;
  }
  await _install(context, file);
}

/// A newer 读给我看 found as the app opens, with nobody asking for it: the
/// APK is measured for the quickest mirror (GitHub last as the fallback),
/// downloaded while the app stays usable, and handed to Android's installer
/// as soon as it is down. A snack bar carries the progress and a Cancel;
/// cancelling (or a download that fails) puts the offer off for a few days.
Future<void> autoInstallUpdate(BuildContext context, AppUpdate update, {Directory? root}) async {
  final is64 = await _svc.is64Bit();
  final apk = is64 ? update.apk64 : update.apk32;
  if (!context.mounted) return;
  if (apk == null) {
    // No APK attached: the dialog, which opens the release page instead.
    await offerUpdate(context, update, root: root);
    return;
  }
  final progress = ValueNotifier<double?>(null);
  final status = ValueNotifier<String?>('正在测量镜像速度…');
  var cancelled = false;
  final stop = Completer<void>();
  final messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentSnackBar();
  final bar = messenger.showSnackBar(SnackBar(
    duration: const Duration(days: 1),
    content: ValueListenableBuilder<String?>(
      valueListenable: status,
      builder: (_, line, __) => ValueListenableBuilder<double?>(
        valueListenable: progress,
        builder: (_, v, __) => Text(
          v == null ? (line ?? '正在下载更新…') : '正在下载更新 ${update.version}：${(v * 100).round()}%',
        ),
      ),
    ),
    action: SnackBarAction(
      label: '取消',
      onPressed: () {
        cancelled = true;
        if (!stop.isCompleted) stop.complete();
      },
    ),
  ));
  String? file;
  try {
    file = await _download(apk, '读给我看-${update.version}.apk', progress, status, stop);
  } on Object {
    file = null;
  }
  bar.close();
  progress.dispose();
  status.dispose();
  if (!context.mounted) return;
  if (file == null) {
    if (cancelled) {
      // Asking again in three days, not at the next opening.
      if (root != null) await AppUpdates.putOff(root, update);
    } else {
      showSnack(context, '这次没能下载更新。网络可用时，下次打开应用会再试。', long: true);
    }
    return;
  }
  await _install(context, file);
}

/// Hand [path] to Android's installer. The first time Android asks whether
/// 读给我看 may install apps; once that is allowed, Install goes on.
Future<void> _install(BuildContext context, String path) async {
  final r = await _svc.installApk(path);
  if (!context.mounted) return;
  if (r == 'notOurs') {
    showSnack(context, '下载到的不是 读给我看 的更新包，所以没有安装。', long: true);
    return;
  }
  if (r != 'permission') return;
  final again = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Android 的一个步骤'),
      content: const Text(
        'Android 打开了一个设置页：请为 读给我看 打开“允许来自此来源的应用”，'
        '然后返回这里，点“安装”。',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('稍后')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('安装')),
      ],
    ),
  );
  if (again == true && context.mounted) await _install(context, path);
}

/// APKs left by earlier updates (about 30 MB each), installed or put off: the
/// folder the installer reads kept every one. Shared pictures stay.
Future<void> sweepUpdateDownloads() async {
  final dir = await _svc.shareDir();
  if (dir == null) return;
  try {
    await for (final e in Directory(dir).list()) {
      if (e is File && e.path.endsWith('.apk')) await e.delete();
    }
  } on FileSystemException {
    // Tried again next start.
  }
}

/// Fetch [url] into the folder the installer can read, as [name], from the
/// fastest mirror first and GitHub last. Stops when [stop] completes, or
/// after 30 seconds with nothing arriving.
Future<String> _download(
  String url,
  String name,
  ValueNotifier<double?> progress,
  ValueNotifier<String?> status,
  Completer<void> stop,
) async {
  // The mirrors are timed now, on this phone and this network: the quickest
  // carries the 160 MB; the others and GitHub are fallbacks.
  final routes = await AppUpdates.rankRoutes(url);
  if (stop.isCompleted) throw const HttpException('下载已取消');
  status.value = '正在下载…';
  Object? last;
  for (final route in routes) {
    if (stop.isCompleted) throw const HttpException('下载已取消');
    progress.value = null;
    try {
      return await _downloadFrom(route, name, progress, stop);
    } on Object catch (e) {
      last = e;
      status.value = '这个线路不通，正在换下一个…';
    }
  }
  throw last ?? const HttpException('没有可用的更新线路');
}

/// One attempt: [url] fetched into the folder the installer can read.
Future<String> _downloadFrom(String url, String name, ValueNotifier<double?> progress, Completer<void> stop) async {
  final dir = await _svc.shareDir();
  if (dir == null) throw const FileSystemException('没有空间存放下载文件');
  final out = File('$dir/$name');
  final part = File('${out.path}.part');
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
  // Closing the client ends whatever it is waiting for with an error.
  unawaited(stop.future.then((_) => client.close(force: true)));
  IOSink? sink;
  try {
    final req = await client.getUrl(Uri.parse(url));
    req.headers.set(HttpHeaders.userAgentHeader, 'DuGeiWoKan');
    final res = await req.close().timeout(const Duration(seconds: 30));
    if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
    // A mirror over its limit answers with a web page, not the APK: try the
    // next route instead of handing Android a file that is not the app.
    final type = res.headers.contentType?.mimeType ?? '';
    if (type.startsWith('text/')) throw const HttpException('镜像返回了网页而不是安装包');
    final total = res.contentLength;
    sink = part.openWrite();
    var got = 0;
    await for (final chunk in res.timeout(const Duration(seconds: 30))) {
      sink.add(chunk);
      got += chunk.length;
      if (total > 0) progress.value = got / total;
    }
    await sink.close();
    sink = null;
    if (total > 0 && got != total) throw const HttpException('下载中途中断了');
    await part.rename(out.path);
    return out.path;
  } finally {
    client.close(force: true);
    try {
      await sink?.close();
    } on Object {
      // Already failed; the part file goes below.
    }
    if (await part.exists()) await part.delete();
  }
}

/// A newer 读给我看 on Google Play (the Play build): offer it. Update shows
/// Play's own prompt and Play downloads it in the background while reading
/// goes on; once it is down, [offerPlayRestart] installs it.
///
/// With [root], offered unasked as the app opens: the reader can skip this
/// version, and Later waits a few days before offering it again.
Future<void> offerPlayUpdate(BuildContext context, PlayUpdateInfo info, {Directory? root}) async {
  if (info.downloaded) {
    offerPlayRestart(context);
    return;
  }
  // Play names a version only by its number: "Later" and "Skip" keep it.
  final asUpdate = AppUpdate(version: 'play-${info.versionCode}', url: '', title: '');
  final size = info.sizeMb;
  final choice = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('有新版本'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Google Play 上有新版 读给我看。'
            '${size == null ? '新版本会在后台下载' : '$size MB 的更新会在后台下载'}，'
            '你照常阅读，之后重启应用就会装上。你的书库和设置都保持不变。',
          ),
          if (root != null) ...[
            const SizedBox(height: Gap.s),
            TextButton(onPressed: () => Navigator.pop(ctx, 'skip'), child: const Text('跳过此版本')),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, 'later'), child: const Text('稍后')),
        FilledButton(onPressed: () => Navigator.pop(ctx, 'update'), child: const Text('更新')),
      ],
    ),
  );
  if (root != null) {
    if (choice == 'skip') await AppUpdates.skip(root, asUpdate);
    if (choice == null || choice == 'later') await AppUpdates.putOff(root, asUpdate);
  }
  if (choice != 'update' || !context.mounted) return;
  if (!await PlayUpdates.start() && context.mounted) {
    showSnack(context, 'Google Play 无法开始更新。请到 Play 商店里再试。', long: true);
  }
}

/// The new version is downloaded: a restart installs it. Shown until the
/// reader taps Restart or closes the app (Play installs it then anyway).
void offerPlayRestart(BuildContext context) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: const Text('新版本已下载。'),
      duration: const Duration(days: 1),
      action: SnackBarAction(label: '重启', onPressed: () => unawaited(PlayUpdates.complete())),
    ));
}
