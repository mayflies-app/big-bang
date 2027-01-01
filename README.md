# Big Bang

**English** · [简体中文](README.zh-Hans.md)

Translate, explain or summarize selected text from the macOS menu bar using an AI service you choose. Answers appear in temporary desktop notes that render Markdown, code, math and Mermaid diagrams.

## Install

Requires macOS 14 or later on Apple Silicon or Intel. Download the Universal DMG from [GitHub Releases](https://github.com/mayflies-app/big-bang/releases/latest) and drag `BigBang.app` to Applications, or install with Homebrew.

```sh
brew tap mayflies-app/tap
brew install --cask bigbang
```

Open Big Bang and choose **Preview Note** from the menu bar to try it offline. Switch between English and Simplified Chinese in **Settings → General**.

## First request

1. In **Settings → Model Service**, enter the API base URL, API type, model name and any required key. Settings save automatically. See [OpenAI and local server examples](docs/usage.md#connect-a-model-service).
2. To use text from other apps, allow Big Bang in **System Settings → Privacy & Security → Accessibility**. Skip this step if you only type or paste into Assistant.
3. Select a paragraph and press ⌃⌥2 for an explanation. Choose **Summarize** in the note title to compare both answers, or select a passage and click **Follow-up**.

| Preset | Default shortcut | Input |
| --- | --- | --- |
| Translate | ⌃⌥1 | Selection |
| Explain | ⌃⌥2 | Selection |
| Summarize | ⌃⌥3 | Selection |
| Assistant | Control + Option + backtick | Type or paste, then press ⌘Enter |

A verified selection can go straight to your model service. Text captured via the clipboard always opens in a draft for review. See [what gets sent and saved](docs/privacy.md).

## Documentation

- [User guide](docs/usage.md) · [Release notes](docs/releases)
- [Development](docs/development.md) · [Localization](docs/localization.md) · [Releasing](docs/releasing.md) · [Contributing](CONTRIBUTING.md)

Maintained by [Mayflies](https://github.com/mayflies-app) · [GitHub Sponsors](https://github.com/sponsors/nshcr) · [MIT license](LICENSE)
