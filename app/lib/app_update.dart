import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'speech_service.dart';

/// A release newer than the one installed.
class AppUpdate {
  const AppUpdate({
    required this.version,
    required this.url,
    required this.title,
    this.apk64,
    this.apk32,
    this.bytes64 = 0,
    this.bytes32 = 0,
  });

  /// "0.6.0".
  final String version;

  /// The release page, where the APK is.
  final String url;
  final String title;

  /// The APKs attached to the release, for 64- and 32-bit phones, if any.
  final String? apk64;
  final String? apk32;
  final int bytes64;
  final int bytes32;

  /// The download's size in MB, rounded up, or null if unknown.
  int? sizeMb({required bool is64}) {
    final b = is64 ? bytes64 : bytes32;
    return b <= 0 ? null : (b / (1024 * 1024)).ceil();
  }
}

/// Whether there is a newer 读给我看 on GitHub.
///
/// 读给我看 is not in a store, so nothing else tells people a new version is
/// out. Every few hours the app asks GitHub for the latest release: one
/// request, no account, nothing sent but the request itself. It can be
/// turned off.
class AppUpdates {
  AppUpdates._();

  static const releasesApi = 'https://api.github.com/repos/kingopenr010077/DuGeiWoKan/releases/latest';

  /// Mirrors of GitHub for the APK download. Which one is quickest changes
  /// from hour to hour, so the order is measured on this phone each time an
  /// update is installed (see [rankRoutes]), not fixed here.
  static const mirrors = [
    'https://proxy.baguoyuyan.com/',
    'https://ghproxy.icu/',
    'https://gh-proxy.com/',
  ];

  /// Every way to ask for the latest release: GitHub itself, then the
  /// mirrors. One request, no account.
  static List<String> get _apiUrls => [releasesApi, for (final m in mirrors) '$m$releasesApi'];

  /// [url]'s ways ordered for this moment: the mirrors measured quickest
  /// first, GitHub last. Speeds differ from day to day and by network, so a
  /// small ranged download is timed from each mirror now. A mirror that fails
  /// or answers with a web page scores zero and is kept only as a fallback.
  static Future<List<String>> rankRoutes(String url) async {
    final mirrorsNow = [for (final m in mirrors) '$m$url'];
    final speeds = await Future.wait([for (final r in mirrorsNow) _probeSpeed(r)]);
    final ranked = [for (var i = 0; i < mirrorsNow.length; i++) (i, mirrorsNow[i], speeds[i])]
      ..sort((a, b) {
        final d = b.$3.compareTo(a.$3);
        return d != 0 ? d : a.$1.compareTo(b.$1);
      });
    return [for (final r in ranked) r.$2, url];
  }

  /// Bytes a second [url] gives for its first half megabyte, or zero when it
  /// cannot be read (blocked, an error page, no answer in time).
  static Future<double> _probeSpeed(String url) async {
    const want = 512 * 1024;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers
        ..set(HttpHeaders.userAgentHeader, 'DuGeiWoKan')
        ..set(HttpHeaders.rangeHeader, 'bytes=0-${want - 1}');
      final res = await req.close().timeout(const Duration(seconds: 8));
      if (res.statusCode != 200 && res.statusCode != 206) {
        await res.drain<void>();
        return 0;
      }
      if ((res.headers.contentType?.mimeType ?? '').startsWith('text/')) {
        await res.drain<void>();
        return 0;
      }
      final watch = Stopwatch()..start();
      var got = 0;
      await for (final chunk in res.timeout(const Duration(seconds: 8))) {
        got += chunk.length;
        if (got >= want) break;
      }
      watch.stop();
      if (got == 0 || watch.elapsedMilliseconds <= 0) return 0;
      return got * 1000 / watch.elapsedMilliseconds;
    } on Object {
      return 0;
    } finally {
      client.close(force: true);
    }
  }

  static const _every = Duration(hours: 6);

  /// How long Later keeps a release from being offered again.
  static const snooze = Duration(days: 3);

  /// The newer release, once one has been seen.
  static final available = ValueNotifier<AppUpdate?>(null);

  static File _file(Directory root) => File('${root.path}/app_update.json');

  static Future<Map<String, Object?>> _read(Directory root) async {
    try {
      final f = _file(root);
      if (await f.exists()) return Map<String, Object?>.from(jsonDecode(await f.readAsString()) as Map);
    } on Object {
      // Start again.
    }
    return {};
  }

  static Future<void> _write(Directory root, Map<String, Object?> state) async {
    try {
      await _file(root).writeAsString(jsonEncode(state));
    } on Object {
      // Next check tries again.
    }
  }

  static Future<bool> enabled(Directory root) async => (await _read(root))['enabled'] != false;

  static Future<void> setEnabled(Directory root, bool on) async =>
      _write(root, {...await _read(root), 'enabled': on});

  /// Whether an update found as the app opens is downloaded and installed by
  /// itself (Android still asks once before installing). On unless turned
  /// off: the app is not in a store, so nothing else would update it.
  static Future<bool> autoInstall(Directory root) async => (await _read(root))['autoInstall'] != false;

  static Future<void> setAutoInstall(Directory root, bool on) async =>
      _write(root, {...await _read(root), 'autoInstall': on});

  /// Ask GitHub, at most every [maxAge] unless [force] ([_every] by default).
  /// As the app opens it is asked every time ([maxAge] zero): a release put
  /// out a minute after the last check must be seen at once, not six hours
  /// later. Returns the newer release, or null when this is the latest (or
  /// the check could not run and [force] is false).
  static Future<AppUpdate?> check(
    Directory root, {
    bool force = false,
    Duration maxAge = _every,
  }) async {
    final state = await _read(root);
    if (!force && state['enabled'] == false) return null;
    var last = DateTime.tryParse(state['checked'] as String? ?? '');
    // A date in the future would keep the stored answer for ever.
    if (last != null && last.isAfter(DateTime.now())) last = null;
    final installed = await const SpeechService().appVersion();
    Map<String, Object?>? latest;
    if (!force && maxAge > Duration.zero && last != null && DateTime.now().difference(last) < maxAge) {
      latest = (state['latest'] as Map?)?.cast<String, Object?>();
    } else {
      latest = await _fetch();
      if (latest == null && force) throw const SocketException('连不上 GitHub，镜像也没有回应');
      if (latest != null) {
        await _write(root, {...state, 'checked': DateTime.now().toIso8601String(), 'latest': latest});
      }
    }
    final update = latest == null ? null : _newer(latest, installed);
    available.value = update;
    return update;
  }

  /// Whether to offer [update] on its own: not when the reader skipped that
  /// version, nor within [snooze] of putting it off. A newer release than
  /// the one put off is offered at once.
  static Future<bool> shouldOffer(Directory root, AppUpdate update, {DateTime? now}) async {
    final state = await _read(root);
    if (state['skipped'] == update.version) return false;
    final later = (state['later'] as Map?)?.cast<String, Object?>();
    if (later == null || later['version'] != update.version) return true;
    final until = DateTime.tryParse(later['until'] as String? ?? '');
    final at = now ?? DateTime.now();
    // Nor for ever, if the clock was wound back.
    return until == null || !at.isBefore(until) || until.difference(at) > snooze;
  }

  /// Later: offer [update] again in [snooze].
  static Future<void> putOff(Directory root, AppUpdate update, {DateTime? now}) async => _write(root, {
        ...await _read(root),
        'later': {'version': update.version, 'until': (now ?? DateTime.now()).add(snooze).toIso8601String()},
      });

  /// Skip this version: never offer [update] on its own again.
  static Future<void> skip(Directory root, AppUpdate update) async =>
      _write(root, {...await _read(root), 'skipped': update.version});

  static Future<Map<String, Object?>?> _fetch() async {
    for (final api in _apiUrls) {
      final body = await _fetchJson(api);
      if (body == null) continue;
      // DuGeiWoKan-1.0.0.apk for 64-bit phones, DuGeiWoKan-1.0.0-32bit.apk
      // for older ones.
      final apks = [
        for (final a in (body['assets'] as List? ?? const []))
          if (a is Map && '${a['name']}'.endsWith('.apk')) a,
      ];
      Map? pick(bool bit32) => apks.where((a) => '${a['name']}'.endsWith('-32bit.apk') == bit32).firstOrNull;
      return {
        'tag': body['tag_name'],
        'url': body['html_url'],
        'title': body['name'],
        'apk64': pick(false)?['browser_download_url'],
        'apk32': pick(true)?['browser_download_url'],
        'bytes64': pick(false)?['size'],
        'bytes32': pick(true)?['size'],
      };
    }
    return null;
  }

  /// The release JSON from [url], or null when that way does not answer with
  /// one (a blocked host, a mirror's error page).
  static Future<Map?> _fetchJson(String url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers
        ..set(HttpHeaders.userAgentHeader, 'DuGeiWoKan')
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      final res = await req.close().timeout(const Duration(seconds: 15));
      if (res.statusCode != 200) {
        await res.drain<void>();
        return null;
      }
      final body = jsonDecode(await res.transform(utf8.decoder).join());
      return body is Map ? body : null;
    } on Object {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static AppUpdate? _newer(Map<String, Object?> latest, String? installed) {
    final tag = (latest['tag'] as String? ?? '').replaceFirst(RegExp('^v'), '');
    if (tag.isEmpty || installed == null) return null;
    if (compareVersions(tag, installed) <= 0) return null;
    return AppUpdate(
      version: tag,
      url: latest['url'] as String? ?? 'https://github.com/kingopenr010077/DuGeiWoKan/releases/latest',
      title: latest['title'] as String? ?? '读给我看 $tag',
      apk64: _ours(latest['apk64']),
      apk32: _ours(latest['apk32']),
      bytes64: (latest['bytes64'] as num?)?.toInt() ?? 0,
      bytes32: (latest['bytes32'] as num?)?.toInt() ?? 0,
    );
  }
}

/// [url] if it is an APK attached to one of 读给我看's own releases; null
/// otherwise, so nothing else is ever offered for install.
String? _ours(Object? url) =>
    url is String &&
            url.startsWith('https://github.com/kingopenr010077/DuGeiWoKan/releases/download/') &&
            // No "..": it would lead out of 读给我看's releases once resolved.
            !url.contains('..') &&
            !url.contains('%')
        ? url
        : null;

/// Compare "0.10.1" with "0.9" as versions: negative, zero or positive.
/// Anything after a "+" or "-" (build numbers, "-beta") is ignored.
@visibleForTesting
int compareVersions(String a, String b) {
  List<int> parts(String v) =>
      [for (final p in v.split(RegExp(r'[+-]')).first.split('.')) int.tryParse(p.trim()) ?? 0];
  final x = parts(a);
  final y = parts(b);
  for (var i = 0; i < (x.length > y.length ? x.length : y.length); i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d;
  }
  return 0;
}
