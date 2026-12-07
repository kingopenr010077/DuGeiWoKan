# 代码审计报告（1.9.7）

审计对象：`app/lib`（223 个 Dart 文件，117,442 行）、`packages/tomevoice_audio`、
`packages/tomevoice_document`、`tools/prepare_android.py`、CI 工作流。

## 一、安全

| 检查项 | 结果 |
| --- | --- |
| 硬编码密钥 / 令牌 / 密码 | 未发现（`api_key\|secret\|token\|password = "…"` 全量扫描为空） |
| 密钥落盘 | AI 密钥、书源密码、同步密码、cookie 存 `.secrets.json`，位于应用私有目录；`.secrets.json`、`sources/cookies.json`、`.ai_usage.json`、`.ai_log.json` 已在 `data_extraction_rules.xml` 中排除于设备迁移，云备份也从不包含 |
| Android 备份 | 只备份小数据（设置、书库源、手记、聊天、统计、标记），不含书库列表、不含密钥 |
| 明文流量 | 无全局 `usesCleartextTraffic`；`targetSdk 36` 默认禁止。仅用户手输 `http://` 时（KOReader 同步、部分 OPDS 源）明确提示“密码会在互联网上明文传输”后才使用 |
| 导出组件 | 9 个 `exported="true"` 均为必要项：`ReadAloudService`（媒体浏览）、5 个桌面小组件、`WidgetConfigActivity`、`OpenActivity`（打开/分享文件）。`ShareProvider`、三个前台服务均 `exported="false"`，Provider 仅授予临时 URI 权限 |
| 第三方统计 / 广告 SDK | 无 Firebase、Sentry、Crashlytics、友盟、Bugly 等；网络请求只发生在用户主动操作（下载、AI、源、更新） |

## 二、权限

仅请求功能所需：`INTERNET`、`ACCESS_NETWORK_STATE`、`FOREGROUND_SERVICE`(+`MEDIA_PLAYBACK`/`DATA_SYNC`)、
`POST_NOTIFICATIONS`、`WAKE_LOCK`、`REQUEST_INSTALL_PACKAGES`（应用内更新）、
`USE_BIOMETRIC`（秘密书架）、`RECORD_AUDIO`（语音输入）、`REQUEST_IGNORE_BATTERY_OPTIMIZATIONS`（朗读/长任务）。
无定位、无通讯录、无短信、无存储全盘权限。Play 变体会自动剔除安装与电池优化两项。

## 三、错误处理

- 全库仅 1 处空 `catch (_) {}`（`neural_voices.dart`，用于线程优先级回滚后 `rethrow`，属正确处理）。
- 其余 `on Object` 分支均带注释说明回退策略（保留旧值、下次重试、报告给用户）。
- 用户可见失败统一走 `friendlyError()` 与 `showSnack`。

## 四、代码质量

- `TODO / FIXME / XXX / HACK`：0 处。
- `debugPrint/print`：32 处，均为日志，不涉及敏感数据。
- `packages/tomevoice_document`：`dart analyze --fatal-infos` → `No issues found!`。
- 应用层以 CI 的 `flutter analyze --no-pub`（info 也视为失败）+ 3 分片 `flutter test` 为门禁；1,382 个用例。

## 五、体积与性能

- `app/lib` 4.8 MB 源码；`app/assets` 6.3 MB；`packages` 43 MB（含 sherpa-onnx 原生库与文档解析）。
- 64 位 APK 约 161 MB，主要来自 sherpa-onnx 原生库与 Piper 语音运行时；语音模型按需下载，不随包发布。
- 最大源文件：`library_store.dart` 4,480 行、`reader_screen.dart` 4,077 行。均为单一职责的长状态机/存储层，未发现循环内重复 IO 或明显热点；已按批次（`_findBatch`）分页处理大书搜索。

## 六、国际化

界面文案已全部中文化（书库、阅读器、设置、AI 设置与聊天、记忆与关系图、系列、对话与手记、
云端与音色、更新与章节、导出与历史）。
有意保留英文：AI 提示词（发送给模型的内容）、模型与品牌名（GitHub、ChatGPT、Gemini、OpenAI、
Kobo、PDF/EPUB、OPDS、Claude、DeepSeek 等）、代码标识符与日志。

## 七、供应链

依赖 12 个（`scrollable_positioned_list`、`material_color_utilities`、`sherpa_onnx`、`archive`、
`xml`、`crypto`、`sqlite3`、`flutter_qjs`、`webview_flutter` 及两个内部包），均为常见开源库，
许可证与 GPL-3.0 兼容；`sherpa_onnx` 固定 1.13.8（2.0 移除 Piper 所需的 eSpeak 数据）。

## 结论

未发现高危问题。本次仅做版本递增（1.9.7 / versionCode 31）与 64 位构建，无功能回退。
