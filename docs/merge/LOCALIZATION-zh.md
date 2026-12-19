# iOS 简体中文本地化检查报告

生成时间：2026-12-19 13:47（由 `python tools/l10n/check_zh.py --report docs/merge/LOCALIZATION-zh.md` 生成）

## 结论

- String Catalog 审计：共 8 个目录、3487 个 key；缺 zh-Hans 或为空的 key **0** 个，缺 zh-Hant 或为空的 key **0** 个。
- 源码可见字符串扫描：扫描 22468 个 Swift 字符串字面量，其中 2304 个是本地化调用点；未在对应 String Catalog 找到的 key **0** 个。
- 有意不翻译（`shouldTranslate: false`）：1 个（如 Dream）。

退出码：0 表示无缺口；1 表示存在上述任一缺口。报告中的“—”表示该目录不含繁体中文。

## String Catalog 审计

| 文件 | 全部 key | 简体中文覆盖 | 繁体中文覆盖 | 不翻译 | 缺口 |
| --- | ---: | ---: | ---: | ---: | ---: |
| native/ios-app/Poki/AppShortcuts.xcstrings | 7 | 7/7 | 7/7 | 0 | 0 |
| native/ios-app/Poki/Chat/Chat.xcstrings | 1 | 1/1 | 1/1 | 0 | 0 |
| native/ios-app/Poki/Chat/ConversationSearch.xcstrings | 6 | 6/6 | 6/6 | 0 | 0 |
| native/ios-app/Poki/InfoPlist.xcstrings | 11 | 11/11 | 11/11 | 0 | 0 |
| native/ios-app/Shared/Entry.xcstrings | 36 | 36/36 | 36/36 | 0 | 0 |
| native/ios-app/Shared/LiveActivity.xcstrings | 226 | 226/226 | 226/226 | 0 | 0 |
| native/ios-app/Shared/Localizable.xcstrings | 3180 | 3179/3179 | 3179/3179 | 1 | 0 |
| native/ios-app/Shared/Status.xcstrings | 20 | 20/20 | 20/20 | 0 | 0 |

有意不翻译的 key（`shouldTranslate: false`，不参与缺口判定）：

- `Localizable` / `Dream`

目录审计未发现缺失或空白的简体中文条目。

## 源码可见字符串扫描

检查的调用点：SwiftUI `Text` / `Button` / `Label` / `Toggle` / `Picker` / `Section` / `TextField` / `SecureField` / `Stepper` / `Link` / `NavigationLink` / `Tab` / `LabeledContent` / `ContentUnavailableView` 等，`.navigationTitle` / `.alert` / `.confirmationDialog` / `.accessibilityLabel` / `.help` 等修饰符，`LocalizedStringResource` / `LocalizedStringKey` / `String(localized:)` / `NSLocalizedString`，`AppLocalization.text`，以及 `SettingsRow(title:)` 的 `LocalizedStringKey` 字面量。插值按 Xcode 规则归一化为 `%@` / `%lld` 等格式占位符。

扫描目录：`native/ios-app/{Poki,PokiWidgets,PokiTunnel,Shared}`（排除测试与生成文件）。

源码扫描未发现缺少对应目录条目的可见本地化字符串。

## 已知非缺口与边界

- `Dream` 是产品内固定名称，`Localizable.xcstrings` 中标记 `shouldTranslate: false`，术语表规定不在任何语言中翻译，因此目录中不提供中文条目是预期状态。
- 仅更换大小写/占位符（如 `Poki`、`API`、`Apple ID`、`OpenAI`、`PIN` 等品牌或缩写）的中文值与英文相同，属于有意保留。
- 源码中以 `Text(verbatim:)` 写死的中文文案（例如此分支 `Poki/Updates` 的既有页面）已是简体中文，但未进入 String Catalog，切换英文/繁体时不会随界面语言变化；它们不在本检查的“缺中文”口径内。
- 运行时动态拼接的 key（如 `LocalizedStringResource(key, table: ...)`）无法静态枚举；对应文案仍由目录审计覆盖。
- 源码扫描只覆盖 `Text` 等本地化调用点的字面量；传入 `String` 参数且未用 `AppLocalization.text` 包裹的文案不会被 SwiftUI 自动本地化，需要构建时另行审查。

## 复跑

```sh
python tools/l10n/check_zh.py
python tools/l10n/check_zh.py --report docs/merge/LOCALIZATION-zh.md
```
