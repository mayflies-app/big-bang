# 大爆炸（Big Bang）

[English](README.md) · **简体中文**

选中一段文字，从 macOS 菜单栏选择翻译、解释或总结，大爆炸就会调用你指定的 AI 服务。回答显示在临时桌面便签中，支持 Markdown、代码、数学公式和 Mermaid 图表。

## 安装

需要 macOS 14 或更高版本，支持搭载 Apple 芯片或 Intel 处理器的 Mac。从 [GitHub Releases](https://github.com/mayflies-app/big-bang/releases/latest) 下载通用版 DMG，将 `BigBang.app` 拖入「应用程序」文件夹。也可以通过 Homebrew 安装。

```sh
brew tap mayflies-app/tap
brew install --cask bigbang
```

打开大爆炸，从菜单栏选择「预览便签」即可离线试用。在「设置 → 常规」中可以切换简体中文和英文。

## 第一次使用

1. 在「设置 → 模型服务」中填写 API 基础地址、API 类型、模型名称和服务所需的密钥。设置会自动保存。可参照 [OpenAI 和本地服务配置示例](docs/usage.zh-Hans.md#连接模型服务)。
2. 要读取其他应用的选中文本，请在「系统设置 → 隐私与安全性 → 辅助功能」中允许大爆炸访问。如果只在「助手」中输入或粘贴文字，可以跳过这一步。
3. 选中一段文字，按 ⌃⌥2 查看解释。在便签标题中切换到「总结」即可对照两份回答，也可以选中一段回答，点按「追问」。

| 预设 | 默认快捷键 | 输入方式 |
| --- | --- | --- |
| 翻译 | ⌃⌥1 | 选中文本 |
| 解释 | ⌃⌥2 | 选中文本 |
| 总结 | ⌃⌥3 | 选中文本 |
| 助手 | Control + Option + 反引号 | 输入或粘贴后按 ⌘Enter |

大爆炸核实选区后可直接将文字发往模型服务。通过剪贴板读取的文字会先显示为草稿，等你确认后再发送。详见[隐私说明](docs/privacy.zh-Hans.md)。

## 文档

- [使用指南](docs/usage.zh-Hans.md) · [版本记录](docs/releases)
- [开发指南](docs/development.zh-Hans.md) · [本地化](docs/localization.zh-Hans.md) · [发布指南](docs/releasing.zh-Hans.md) · [贡献指南](CONTRIBUTING.zh-Hans.md)

由 [Mayflies](https://github.com/mayflies-app) 维护 · [GitHub Sponsors](https://github.com/sponsors/nshcr) · [MIT 许可证](LICENSE)
