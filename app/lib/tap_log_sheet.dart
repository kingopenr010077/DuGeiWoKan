import 'package:flutter/material.dart';

import 'note_log_sheet.dart';
import 'prefs.dart';
import 'tap_log.dart';
import 'ui.dart' show sheetMotion;
import 'voice_log_sheet.dart' show voiceLogHeader;

/// About > Tap log: turn it on, see what it says so far, share it as a file
/// (to whoever is helping with buttons that do not answer), or clear it.
/// Nothing is sent from the app.
Future<void> showTapLog(BuildContext context) {
  // Read here, while the context is the app's: the header is made later.
  final view = View.of(context);
  final size = view.physicalSize / view.devicePixelRatio;
  final phoneStill = MediaQuery.of(context).disableAnimations && (ListeningPrefs.loaded?.animations ?? true);
  return showModalBottomSheet<void>(
    context: context,
    sheetAnimationStyle: sheetMotion(context),
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => TapLogSheet(screen: size, phoneStill: phoneStill),
  );
}

/// The lines at the top of a shared tap log: the app and the phone (as the
/// voice log's), the screen's size and whether animations are on.
Future<List<String>> tapLogHeader({required Size screen, required bool phoneStill}) async {
  final lines = await voiceLogHeader();
  final animations = !(ListeningPrefs.loaded?.animations ?? true)
      ? '在读给我看 中已关闭'
      : (phoneStill ? '被手机移除' : '开启');
  return [
    ...lines,
    '屏幕：${screen.width.round()} x ${screen.height.round()} dp',
    '动画：$animations',
  ];
}

class TapLogSheet extends StatelessWidget {
  const TapLogSheet({super.key, required this.screen, required this.phoneStill});

  final Size screen;
  final bool phoneStill;

  @override
  Widget build(BuildContext context) => NoteLogSheet(
        log: TapLog.instance,
        title: '点击日志',
        intro: '用于需要反复点击的按钮。开启期间，读给我看 会记录手指落下的位置、停留多久、'
            '下面是哪个按钮、这次点击有没有响应，以及界面卡住的时刻。'
            '绝不记录书中的文字或你输入的内容。像平常一样使用应用，'
            '然后把文件分享给帮你排查的人。',
        switchTitle: '记录点击日志',
        onWords: '开启：记录每次点击',
        summary: tapLogSummary,
        text: tapLogText,
        header: () => tapLogHeader(screen: screen, phoneStill: phoneStill),
      );
}
