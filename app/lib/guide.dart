import 'dart:io';

import 'package:flutter/material.dart';

import 'brand.dart';
import 'theme.dart';
import 'ui.dart';
import 'store_build.dart';

/// Show the guide over the app (Settings asks for it again).
Future<void> showGuide(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const GuideScreen()));

/// Show the guide to the AI and the memory: on the AI page's first opening,
/// and from its "AI 的工作原理" button.
Future<void> showAiGuide(BuildContext context) => Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => const GuideScreen(cards: aiGuideCards, heading: 'AI and memory', finish: 'Got it')));

/// A short guide to 读给我看: bringing books in, pressing play, the
/// phone's voices and the natural ones, and the page's taps, holds and
/// bars. Four cards, swiped or stepped through, and skipped at any one.
/// Shown by itself once, on a new install's first launch (see HomeShell),
/// and from Settings whenever asked.
///
/// Drawn from the app's own pieces (its ground, type, icons and accent):
/// nothing to download or unpack. Each card is read by TalkBack as it
/// arrives: its title is a live heading, and the steps through it are
/// buttons with names.
class GuideScreen extends StatefulWidget {
  const GuideScreen({super.key, this.cards = _cards, this.heading = '读给我看', this.finish = 'Start reading'});

  /// The cards, in order.
  final List<GuideCard> cards;

  /// The line beside the mark, at the top.
  final String heading;

  /// The last card's button.
  final String finish;

  /// Whether a first launch shows the guide by itself. Off in tests, as the
  /// starter shelf is: a test's empty library is not someone new.
  static bool onFirstLaunch = !Platform.environment.containsKey('FLUTTER_TEST');

  @override
  State<GuideScreen> createState() => _GuideScreenState();
}

/// One card: what it is about, in a line, and the few things to know.
class GuideCard {
  const GuideCard(this.icon, this.title, this.lede, this.points);

  final IconData icon;
  final String title;
  final String lede;
  final List<(IconData, String)> points;
}

const _cards = <GuideCard>[
  GuideCard(
    Icons.library_add_outlined,
    '把你的书带进来',
    'EPUB、PDF、DjVu、Word、MOBI、FB2 和纯文本，在手机上朗读。',
    [
      (Icons.add_rounded, '在书库顶部添加书籍：手机里的文件，或者一个链接。'),
      (Icons.local_library_outlined, '菜单里的“找书 → 书库目录”：可下载的免费经典。'),
      if (playBuild)
        (Icons.travel_explore_rounded, '菜单里的“找书”：通过网络小说书源列表找网络小说。')
      else
        (Icons.travel_explore_rounded, '菜单里的“找书”：从各个网站读网络小说。'),
    ],
  ),
  GuideCard(
    Icons.play_arrow_rounded,
    '按下播放',
    '打开一本书，按下播放。页面会跟着声音走，正在读的句子会亮起来。',
    [
      (Icons.speed_rounded, '速度、音色和定时关闭都在播放条上。'),
      (Icons.swipe_up_rounded, '把播放条向上滑，打开正在播放。'),
      (Icons.notifications_none_rounded, '离开这本书它也会继续读：可以在书库或通知里暂停。'),
    ],
  ),
  GuideCard(
    Icons.record_voice_over_rounded,
    '两种音色',
    '任何书都能用其中任一种，而且每本书各自保留自己的设置。',
    [
      (Icons.phone_android_rounded, '手机自带的音色：已经装好，而且可以离线使用。'),
      (Icons.auto_awesome_rounded, '自然语音听起来像真人：下载一次，之后也能离线朗读。'),
      (Icons.tune_rounded, '点播放条上的音色就能更换，或者试试自然语音。'),
    ],
  ),
  GuideCard(
    Icons.touch_app_outlined,
    '点按、长按和工具栏',
    '阅读时，页面会让开，不打扰你。',
    [
      (Icons.touch_app_outlined, '点一下页面收起工具栏，再点一下调回来。分页模式下点两侧翻页。'),
      (Icons.back_hand_outlined, '长按一句话可以从那里读起、存为摘录，或者查一个词。'),
      (Icons.text_fields_rounded, '顶部的阅读设置：字体、光线和自动滚动。'),
    ],
  ),
];

class _GuideScreenState extends State<GuideScreen> {
  final _pages = PageController();
  int _at = 0;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  bool get _last => _at == widget.cards.length - 1;

  void _go(int to) {
    final d = Motion.of(context, Motion.page);
    if (d == Duration.zero) {
      _pages.jumpToPage(to);
    } else {
      _pages.animateToPage(to, duration: d, curve: Motion.emphasized);
    }
  }

  void _close() => Navigator.of(context).maybePop();

  @override
  Widget build(BuildContext context) => Scaffold(
        body: DecoratedBox(
          decoration: Skin.groundDecoration(context),
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.page, Gap.s, Gap.s, 0),
                  child: Row(
                    children: [
                      const ExcludeSemantics(child: BrandMark(size: 32)),
                      const SizedBox(width: Gap.m),
                      Expanded(child: Text(widget.heading, style: Skin.title(context, size: 20))),
                      TextButton(onPressed: _close, child: const Text('跳过')),
                    ],
                  ),
                ),
                Expanded(
                  child: PageView.builder(
                    controller: _pages,
                    itemCount: widget.cards.length,
                    onPageChanged: (i) => setState(() => _at = i),
                    itemBuilder: (context, i) => _card(context, i),
                  ),
                ),
                ExcludeSemantics(child: _dots(context)),
                Padding(
                  padding: const EdgeInsets.fromLTRB(Gap.s, Gap.m, Gap.page, Gap.l),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      // Its room kept on the first card too, where it is
                      // neither shown nor tapped nor read out, so the
                      // buttons stay where they are as the cards go by.
                      Visibility(
                        visible: _at > 0,
                        maintainState: true,
                        maintainAnimation: true,
                        maintainSize: true,
                        child: TextButton(onPressed: () => _go(_at - 1), child: const Text('返回')),
                      ),
                      Flexible(
                        child: FilledButton(
                          onPressed: _last ? _close : () => _go(_at + 1),
                          child: Text(_last ? widget.finish : 'Next'),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _card(BuildContext context, int i) {
    final card = widget.cards[i];
    final ink = Skin.accentInkOf(context);
    return Center(
      // A large text size still fits: the card scrolls.
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(Gap.page + Gap.s, Gap.l, Gap.page + Gap.s, Gap.l),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(color: Skin.accentOf(context).withValues(alpha: 0.16), shape: BoxShape.circle),
                  child: Icon(card.icon, size: 34, color: ink),
                ),
              ),
              const SizedBox(height: Gap.xl),
              Eyebrow('第 ${i + 1} / ${widget.cards.length} 页'),
              const SizedBox(height: Gap.xs),
              // Read out as the card arrives, swiped to or stepped to.
              Semantics(
                header: true,
                liveRegion: true,
                child: Text(card.title, style: Skin.title(context, size: 32, weight: FontWeight.w500)),
              ),
              const SizedBox(height: Gap.m),
              Text(
                card.lede,
                style: Skin.ui(size: 16, weight: FontWeight.w400, color: Skin.inkSoftOn(context)).copyWith(height: 1.45),
              ),
              const SizedBox(height: Gap.xl),
              for (final (icon, text) in card.points)
                Padding(
                  padding: const EdgeInsets.only(bottom: Gap.l),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ExcludeSemantics(child: Icon(icon, size: 22, color: ink)),
                      const SizedBox(width: Gap.l),
                      Expanded(
                        child: Text(
                          text,
                          style: Skin.ui(size: 15, weight: FontWeight.w500, color: Skin.inkOn(context))
                              .copyWith(height: 1.4),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Where the cards stand: the one shown drawn long, in the accent.
  Widget _dots(BuildContext context) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < widget.cards.length; i++)
            AnimatedContainer(
              duration: Motion.of(context, Motion.standard),
              curve: Motion.out,
              margin: const EdgeInsets.symmetric(horizontal: 3),
              width: i == _at ? 22 : 8,
              height: 8,
              decoration: BoxDecoration(
                color: i == _at ? Skin.accentMarkOf(context) : Skin.inkFaintOn(context).withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(Radii.pill),
              ),
            ),
        ],
      );
}

/// The guide to the AI and the memory: six cards, from a key to a sequel.
const aiGuideCards = <GuideCard>[
  GuideCard(
    Icons.key_rounded,
    '你自己的 AI',
    '读给我看 用你自己的密钥直接在这台手机上跟 AI 对话。没有 读给我看 的服务器。',
    [
      (Icons.add_rounded, '在 AI 聊天里的齿轮（AI 设置）添加密钥：Google Gemini、OpenRouter、Groq、Inception、OpenAI、AgentRouter、100milionseek 或类似服务都可以。免费额度也能用。'),
      (Icons.sync_rounded, '密钥可以加任意多个。某个用完额度就会休息。构建默认只用第一个密钥，'
          '除非你允许下一个接替。'),
      (Icons.lock_outline_rounded, '在你添加密钥之前，书的任何内容都不会被发送；私密书架上的书永远不会发送。'),
    ],
  ),
  GuideCard(
    Icons.auto_awesome_rounded,
    '为每本书建立记忆',
    'AI 会逐章读一遍这本书，并记下笔记：谁是谁、发生了什么、发生在哪里。',
    [
      (Icons.menu_book_rounded, '在书的页面上打开“记忆”，按“构建记忆”。'),
      (Icons.schedule_rounded, '用免费密钥读一本长书要几个小时。它会在后台继续，如果在 AI 设置里允许，关闭 读给我看 后也会继续。'),
      (Icons.download_rounded, '网络小说会先补齐缺少的章节。记忆读完后，“释放空间”会删掉那些章节文件，记忆本身保留。'),
    ],
  ),
  GuideCard(
    Icons.forum_outlined,
    '聊聊这本书',
    '关于故事的任何问题都可以问。回答会说明它来自哪些章节。',
    [
      (Icons.auto_awesome_outlined, '在书里点播放条上方的闪光图标。“聊聊”会在页面上打开，书照常继续读。'),
      (Icons.record_voice_over_rounded, '回答可以用正在读书的音色念出来。'),
      (Icons.edit_outlined, '每次对话都会存进这本书的随笔，和你的文字放在一起。'),
      (Icons.chat_outlined, '菜单里的“AI 聊天”：围绕一本书、几本书或所有书的长对话，随时可以回来接着聊。'),
    ],
  ),
  GuideCard(
    Icons.back_hand_outlined,
    '长按来提问',
    '在页面上长按一句话，然后选择：',
    [
      (Icons.help_outline_rounded, '解释这句：说说这句话在故事当前情节里的意思。'),
      (Icons.badge_outlined, '这是谁或什么：这本书的记忆目前关于这个名字的记录。没有的话，可以问 AI 或上网搜索。'),
      (Icons.history_rounded, '离开几天回来？“前情提要…”会告诉你之前发生了什么。'),
    ],
  ),
  GuideCard(
    Icons.hub_outlined,
    '人物图谱',
    '记忆里遇到过的所有人物和事物，以及它们之间的关联。',
    [
      (Icons.groups_outlined, '“人物”列出人、地点和事物。长按可以改名，或者把两个其实相同的合并。'),
      (Icons.hub_outlined, '图谱会画出任何一个人周围的关系网。点一个点以它为中心；滑到某一章可以看当时的关系。'),
      (Icons.lightbulb_outline_rounded, '猜测：写下你的猜想，书里揭晓时记忆会告诉你。'),
    ],
  ),
  GuideCard(
    Icons.shield_outlined,
    '始终由你掌控',
    '剧透、隐私和系列，每本书都由你决定。',
    [
      (Icons.visibility_off_outlined, '防剧透，在书的“记忆”里：AI 只根据你读过的内容回答。默认关闭，需要你手动打开。'),
      (Icons.block_rounded, '在“记忆”的菜单里可以让这本书远离 AI：它的任何内容都不会被发送。'),
      (Icons.link_rounded, '续集可以从上一本接着来，里面的人物也会跟过来。'),
      (Icons.flag_outlined, '可以举报“聊聊”里的任何回答；AI 设置 → “发送了什么”会列出用你的密钥发出的每次请求。'),
    ],
  ),
];
