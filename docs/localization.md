# Localization

## Supported Languages

The app supports Simplified Chinese (`zh-Hans`) and English (`en`). On first launch, it chooses the first supported language in macOS preference order, falling back to English. Language choices always use their own names: **简体中文** and **English**.

## Runtime Behavior

An explicit selection is saved immediately. Existing windows, menus, app-generated notices, errors and accessibility labels update without restarting. macOS-owned permission dialogs use the system language.

Language changes update untouched built-in preset names and prompts. Customized names, prompts, presets, UUIDs, order and shortcuts are preserved. Generated note text remains unchanged.

## Adding UI Copy

### Resource tables

| Table | Purpose |
| --- | --- |
| `Resources/{en,zh-Hans}.lproj/InfoPlist.strings` | macOS reads the system keys `CFBundleName`, `CFBundleDisplayName` and `NSAccessibilityUsageDescription`. Keep the display name and permission fallback in `Resources/Info.plist` aligned with English. Preserve the unlocalized bundle identity `BigBang`. |
| `Sources/BigBangCore/Resources/{en,zh-Hans}.lproj/Localizable.strings` | Current UI, built-in preset names (`builtin.*`), instructions (`prompt.*`) and local preview. Translate `demo.output` as a complete Markdown document. The preview splits it for playback. |
| `Sources/BigBangCore/Resources/{en,zh-Hans}.lproj/PresetHistory.strings` | Frozen defaults for comparing saved presets during upgrades. Keep the exact text and whitespace for each version and language. Missing history leaves the saved text intact. |

### Keys and display

1. Use two lower camel case segments, such as `general.language` or `api.status`. Choose a stable feature and purpose. Keep punctuation and placeholders in the translation. Reuse a key when the meaning and grammatical context match.
2. Add a case to [L10n.Key](../Sources/BigBangCore/LocalizationKey.swift) and insert the key in sorted order in both active tables. Match argument types and order across languages. Use a complete phrase so translators control word order and punctuation.
3. For labels use `L10n.string(.generalLanguage, language: language)`. For formatted text use `L10n.format(.appVersion, version, language: language)`. Language names always resolve in their own language. Keep API parameters, persisted values and accessibility identifiers separate from display labels.
4. Pass errors as `AppError(.apiStatus, String(status))` or `AppError(.selectionEmpty)`. Compare the key for control flow and render with `message(language:)` when displaying the error. Preserve unknown messages with `AppError.literal`. Never look up model output, user content or rendered messages as keys.

The shared `LocalizationResources.swift` resolves the requested language, then English, then the key. The packaged app loads `BigBang_BigBangCore.bundle` from its own resources. SwiftPM tests use `Bundle.module`. Xcode builds obtain the same resource bundle through the local `BigBangCore` package product.

## Validation

Run resource and localization unit tests with `./scripts/app.py test`. For a prebuilt bundle, use the common native localization entrypoint:

```sh
./scripts/app.py test --native --case localization \
  --app /Applications/BigBang.app \
  --output /private/tmp/big-bang-localization --timeout-seconds 90
```

Use a visible macOS desktop and a fresh output directory. The existing product runner writes `manifest.json`, `localization-flow.json`, logs, and bilingual window previews. A native failure, incomplete check, timeout, or failed cleanup makes the run fail; inspect its artifacts before retrying.

The fixture uses isolated preferences and native Settings controls to switch both ways without restarting. It checks existing notes, menus, errors, accessibility labels, formatted text, preset preservation, and saved language selection. It does not read Keychain, contact a model, or change real login items. macOS-owned permission dialogs follow the system language.

The shared recorder owns a fresh preference suite and `fixture-data` directory for each localization run. It removes both after the owned fixture process ends, including failure, timeout, and interruption, and records cleanup independently in the manifest. The production BigBang process and its settings remain untouched. Progress, reports, logs, and screenshots are retained as evidence.

For real cleanup checks, set `MACOS_LOCALIZATION_TEST_MODE=fail` to fail after native English controls, menus, and an existing note are verified. Set it to `hold` to pause at the same point for a deadline or Ctrl-C check. Wait for `localization-progress.json` with `stage: english-visible` before interrupting. These scenarios must return a failure even when cleanup succeeds; use a fresh output directory for each run.
