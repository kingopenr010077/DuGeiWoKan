import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import 'error_log.dart';
import 'speech_service.dart';
import 'store_build.dart';
import 'theme.dart';
import 'ui.dart';

/// Where a report goes: a new issue on the project's GitHub.
const issuesUrl = 'https://github.com/kingopenr010077/DuGeiWoKan/issues/new';

/// Where a report goes from the Play version: an email to the developer,
/// which the reader sends from their own email app.
const reportEmail = 'nofilterr.agency@gmail.com';

/// The longest link a report is put in: GitHub turns away a new issue's
/// address much past 8,000 characters, so the oldest errors give way first.
const reportLinkMax = 7000;

/// The most errors a report holds, newest first, and the lines of each
/// one's stack it shows.
const reportErrors = 5;
const reportFrames = 8;

/// A problem report: the issue's title and the text it opens with.
typedef ProblemReport = ({String title, String body});

/// "Nothing A059", "Google Pixel 8": the maker, unless the model already
/// says it.
String deviceName(DeviceInfo d) {
  final maker = d.maker.trim();
  final model = d.model.trim();
  if (maker.isEmpty || model.toLowerCase().startsWith(maker.toLowerCase())) return model;
  return '${maker[0].toUpperCase()}${maker.substring(1)} $model'.trim();
}

/// Every word a report says: what happened (the reader's to write), this
/// app and phone, and the last errors from the log, newest first, as many
/// as keep the link that opens it on GitHub within [maxLink] characters.
/// [errors] are the log's, oldest first. Only this version's errors are sent:
/// those an older version met were fixed since or not met again, and sent
/// again they read as new (issues #24, #25 and #28 were one 1.4.1 error).
/// They are counted, and stay on the phone.
ProblemReport problemReport({
  required String version,
  DeviceInfo? device,
  required List<ErrorEntry> errors,
  int maxLink = reportLinkMax,
}) {
  bool older(ErrorEntry e) => version.isNotEmpty && e.version.isNotEmpty && e.version != version;
  final earlier = errors.where(older).toList();
  final current = errors.where((e) => !older(e)).toList();
  final versions = {for (final e in earlier.reversed) e.version}.toList();
  final olderLine = earlier.isEmpty
      ? null
      : '另有 ${earlier.length} 条来自'
          '${versions.length == 1 ? '读给我看 ${versions.single}' : '更早版本（${versions.join('、')}）'}'
          '的错误保存在手机上，这里没有列出：它们已经修复，或者在 $version 里没有再出现。';
  final app = version.isEmpty ? '读给我看' : '读给我看 $version';
  final title = 'Problem in $app';
  final name = device == null ? '' : deviceName(device);
  final phone = [
    '- $app',
    if (device != null && device.android.isNotEmpty)
      '- Android ${device.android}${device.sdk > 0 ? ' (API ${device.sdk})' : ''}',
    if (name.isNotEmpty) '- $name',
  ];
  String body(List<ErrorEntry> shown) {
    final left = current.length - shown.length;
    return [
      '### What happened',
      '',
      'Say what you were doing, and what went wrong.',
      '',
      '### This phone',
      '',
      ...phone,
      '',
      '### Last errors',
      '',
      if (current.isEmpty && earlier.isEmpty)
        '无：这台手机上的错误日志是空的。'
      else if (current.isEmpty)
        '这个版本没有错误。'
      else if (shown.isEmpty)
        '手机上的日志有 ${current.length} 条错误，'
            '但连最新的一条都太长，无法用这种方式发送。'
      else ...[
        "From the error log 读给我看 keeps on the phone, newest first. It never holds a book's title or text.",
        '',
        '```',
        for (final (i, e) in shown.indexed) ...[
          if (i > 0) '',
          ..._lines(e),
        ],
        '```',
        if (left > 0) ...[
          '',
          '还有 $left 条更早的错误保存在手机上，'
              '为了让这份报告简短，这里没有列出。',
        ],
      ],
      if (olderLine != null) ...['', olderLine],
    ].join('\n');
  }

  final newest = current.reversed.take(reportErrors).toList();
  for (var n = newest.length; n > 0; n--) {
    final report = (title: title, body: body(newest.sublist(0, n)));
    if (reportLink(report).toString().length <= maxLink) return report;
  }
  return (title: title, body: body(const []));
}

/// One error as a report shows it: when, in which version, from which side
/// and how often; what it said; where.
List<String> _lines(ErrorEntry e) {
  final t = e.time.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  final when = '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)} UTC';
  return [
    [
      when,
      if (e.version.isNotEmpty) e.version,
      e.from == 'android' ? 'Android' : 'app',
      if (e.count > 1) '${e.count} times',
    ].join(' · '),
    e.message,
    ...e.stack.split('\n').where((l) => l.isNotEmpty).take(reportFrames),
  ];
}

/// The address that opens [report] on GitHub as a new issue, filled in.
Uri issueLink(ProblemReport report) =>
    Uri.parse(issuesUrl).replace(queryParameters: {'title': report.title, 'body': report.body});

/// The address that opens [report] as an email to [reportEmail], filled in.
/// Spaces as %20, not +, which email apps would show as it is.
Uri mailLink(ProblemReport report) => Uri.parse(
      'mailto:$reportEmail?subject=${Uri.encodeComponent(report.title)}&body=${Uri.encodeComponent(report.body)}',
    );

/// Where Send opens [report]: GitHub, or an email in the Play version.
Uri reportLink(ProblemReport report) => playBuild ? mailLink(report) : issueLink(report);

/// About > Report a problem: the whole report, word for word as it would be
/// sent, and a button that opens it on GitHub, filled in, for the reader to
/// read again, change and send there themselves. Nothing is sent from the
/// app, and nothing at all unless they send it.
Future<void> showProblemReport(BuildContext context) async {
  const svc = SpeechService();
  final version = await svc.appVersion() ?? '';
  ErrorLog.instance.version = version;
  final device = await svc.deviceInfo();
  final report = problemReport(version: version, device: device, errors: ErrorLog.instance.entries);
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    sheetAnimationStyle: sheetMotion(context),
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => ProblemReportSheet(report: report),
  );
}

/// The report as it would be sent, with Copy and Open GitHub.
class ProblemReportSheet extends StatelessWidget {
  const ProblemReportSheet({super.key, required this.report});

  final ProblemReport report;

  String get _text => '${report.title}\n\n${report.body}';

  Future<void> _copy(BuildContext context) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    await Clipboard.setData(ClipboardData(text: _text));
    if (!context.mounted) return;
    Navigator.of(context).pop();
    messenger?.showSnackBar(const SnackBar(content: Text('已复制。粘贴到任意位置即可发送。')));
  }

  Future<void> _open(BuildContext context) async {
    final opened = await const SpeechService().openUrl(reportLink(report).toString());
    if (!context.mounted) return;
    if (opened) {
      Navigator.of(context).pop();
    } else {
      showSnack(
        context,
        playBuild
            ? '这台手机上没有邮件应用能打开它。请复制报告，发送到 $reportEmail。'
            : '这台手机上没有浏览器能打开它。请改为复制报告。',
      );
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SheetHeader('报告问题', subtitle: '此处不会发送任何内容'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Gap.xl),
                child: Text(
                  playBuild
                      ? '这是完整的报告原文。点“用邮件打开”后，内容会自动填入邮件，'
                          '你可以先阅读、修改，再自己发送。'
                      : '这是完整的报告原文。点“在 GitHub 打开”后，内容会自动填入，'
                          '你可以先阅读、修改，再自己提交。',
                  style: Skin.ui(size: 14, weight: FontWeight.w400, color: Skin.inkSoftOn(context))
                      .copyWith(height: 1.4),
                ),
              ),
              const SizedBox(height: Gap.m),
              Flexible(
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: Gap.l),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(Radii.row),
                    border: Border.all(color: Skin.outlineOn(context)),
                  ),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(Gap.m),
                    child: SelectableText(
                      _text,
                      style: Skin.ui(size: 12.5, weight: FontWeight.w400, color: Skin.inkOn(context), tabular: true)
                          .copyWith(height: 1.45),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(Gap.l, Gap.m, Gap.l, Gap.m),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => unawaited(_copy(context)),
                        icon: const Icon(Icons.copy_rounded, size: 18),
                        label: const Text('复制'),
                      ),
                    ),
                    const SizedBox(width: Gap.m),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () => unawaited(_open(context)),
                        icon: const Icon(playBuild ? Icons.mail_outline_rounded : Icons.open_in_new_rounded, size: 18),
                        label: const Text(playBuild ? '用邮件打开' : '在 GitHub 打开'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
}
