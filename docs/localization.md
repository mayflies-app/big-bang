# Localization

**English** · [简体中文](localization.zh-Hans.md)

On first launch, Big Bang uses the first Chinese or English entry in macOS language preferences, defaulting to English. The choices always read **简体中文** and **English**. Switching languages updates open windows, menus, errors and accessibility labels immediately. System dialogs follow macOS.

## Add UI text

1. Add a case to [L10n.Key](../Sources/BigBangCore/LocalizationKey.swift). Use a stable two-part key such as `general.language`.
2. Insert the key in sorted order in the [English](../Sources/BigBangCore/Resources/en.lproj/Localizable.strings) and [Simplified Chinese](../Sources/BigBangCore/Resources/zh-Hans.lproj/Localizable.strings) tables. Translate complete phrases with punctuation. Match placeholder types and argument order.
3. Resolve text at display time with `L10n.string(.generalLanguage, language: language)` or `L10n.format(.appVersion, version, language: language)`. Keep accessibility identifiers and stored values independent of the display language.

For errors such as `AppError(.apiStatus, String(status))`, branch on the key and display `message(language:)`. Map known service errors to keys and use a generic message for unknown codes. Keep raw provider messages out of the UI.

The note renderer uses the note’s language for image placeholders and diagram errors. Update both languages in [renderer.mjs](../tools/markdown/renderer.mjs), preserve author-supplied alt text, then [test and rebuild the renderer](../tools/markdown/README.md).

## Change defaults and system text

- Built-in preset names and instructions use `builtin.*` and `prompt.*`. Preserve earlier defaults byte for byte in the [English](../Sources/BigBangCore/Resources/en.lproj/PresetHistory.strings) and [Simplified Chinese](../Sources/BigBangCore/Resources/zh-Hans.lproj/PresetHistory.strings) history tables. [ConfigurationArchive](../Sources/BigBangCore/ConfigurationArchive.swift) compares them during upgrades to protect user edits. Preserve UUIDs, order and shortcuts.
- Translate `demo.output` as a complete Markdown document. Keep all four paragraphs and the bold opening line.
- Update bundle names and the Accessibility description in the [English](../Resources/en.lproj/InfoPlist.strings) and [Simplified Chinese](../Resources/zh-Hans.lproj/InfoPlist.strings) system tables. Match the English fallback in [Info.plist](../Resources/Info.plist) and keep the bundle identity `BigBang`.

## Verify both languages

Run `./scripts/app.py test` for resource checks. On a visible Mac desktop, run the isolated language-switch test from the repository root.

```sh
./Tests/Tools/acceptance.py localization
```

Add `--app dist/dev/BigBang.app` to reuse a current build. In the printed output directory, inspect `localization/manifest.json`, `localization/localization-flow.json` and the window previews. Check both switch directions, saved language, accessibility labels and preservation of custom presets and note content.

### Test cleanup after interruption

The acceptance runner waits for the active case to finish on Ctrl-C. To interrupt the fixture itself, use the native runner directly with a current build and a fresh output directory.

```sh
out=$(mktemp -d "$PWD/dist/localization.XXXXXX")
echo "$out"
MACOS_LOCALIZATION_TEST_MODE=hold ./scripts/app.py test --native --case localization \
  --app "$PWD/dist/dev/BigBang.app" --output "$out"
```

Wait for `localization-progress.json` to report `english-visible`, then press Ctrl-C or let the test time out. Set the mode to `fail` for an immediate failure at that checkpoint. Each run should fail while `manifest.json` reports `localizationFixture.passed` as true to confirm cleanup.
