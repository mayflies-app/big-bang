# 界面本地化

[English](localization.md) · **简体中文**

首次启动时，大爆炸按 macOS 的首选语言顺序，采用最先出现的中文或英文。两者都没有时使用英文。语言选项始终显示为 **简体中文** 和 **English**。切换后，已打开的窗口、菜单、错误提示和辅助功能标签立即更新。系统对话框沿用 macOS 的语言。

## 添加界面文案

1. 在 [L10n.Key](../Sources/BigBangCore/LocalizationKey.swift) 中添加枚举项。键名由两部分组成，例如 `general.language`，确定后应保持稳定。
2. 按键名顺序将新键插入[英文](../Sources/BigBangCore/Resources/en.lproj/Localizable.strings)和[简体中文](../Sources/BigBangCore/Resources/zh-Hans.lproj/Localizable.strings)资源表。翻译完整语句和标点，两种语言的占位符类型与参数顺序须一致。
3. 显示时再调用 `L10n.string(.generalLanguage, language: language)` 或 `L10n.format(.appVersion, version, language: language)`。辅助功能标识符和持久化的值应独立于界面语言。

处理 `AppError(.apiStatus, String(status))` 等错误时，按键名判断错误类型，显示时调用 `message(language:)`。将已知的服务错误映射到相应键名，未知错误码使用通用提示。不要直接显示服务端返回的错误原文。

图片占位文字和图表错误提示随便签语言切换。在 [renderer.mjs](../tools/markdown/renderer.mjs) 中同步修改两种语言的文案，保留作者提供的图片替代文本，再[测试并重新构建渲染器](../tools/markdown/README.zh-Hans.md)。

## 修改默认预设和系统文案

- 内置预设的名称和指令分别使用 `builtin.*` 和 `prompt.*`。在[英文](../Sources/BigBangCore/Resources/en.lproj/PresetHistory.strings)和[简体中文](../Sources/BigBangCore/Resources/zh-Hans.lproj/PresetHistory.strings)历史表中逐字节保留旧版默认值。[ConfigurationArchive](../Sources/BigBangCore/ConfigurationArchive.swift) 在升级时据此识别并保留用户的修改。预设的 UUID、顺序和快捷键也须保留。
- 将 `demo.output` 作为完整的 Markdown 文档翻译。保留四个段落和开头的加粗标题。
- 在[英文](../Resources/en.lproj/InfoPlist.strings)和[简体中文](../Resources/zh-Hans.lproj/InfoPlist.strings)系统资源表中更新应用名称和辅助功能权限说明。同步更新 [Info.plist](../Resources/Info.plist) 的英文回退文案，保留应用包名称 `BigBang`。

## 验证两种语言

运行 `./scripts/app.py test` 检查资源。在有可见桌面的 Mac 上，从仓库根目录运行隔离的语言切换测试。

```sh
./Tests/Tools/acceptance.py localization
```

添加 `--app dist/dev/BigBang.app` 可复用最新构建。在命令打印的输出目录中，查看 `localization/manifest.json`、`localization/localization-flow.json` 和窗口预览图。检查中英文双向切换、语言选择的保存和辅助功能标签，并确认自定义预设和便签内容得以保留。

### 验证中断后的清理

在验收脚本中按 Ctrl-C 会等待当前用例结束。要中断测试进程本身，请用最新构建和全新的输出目录直接运行原生测试。

```sh
out=$(mktemp -d "$PWD/dist/localization.XXXXXX")
echo "$out"
MACOS_LOCALIZATION_TEST_MODE=hold ./scripts/app.py test --native --case localization \
  --app "$PWD/dist/dev/BigBang.app" --output "$out"
```

等 `localization-progress.json` 中出现 `english-visible` 后按 Ctrl-C，或等待测试超时。将模式改为 `fail` 可在这个检查点立即触发失败。这几种情况都应报告测试失败，同时应在 `manifest.json` 中确认 `localizationFixture.passed` 为真，表示清理成功。
