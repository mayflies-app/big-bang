# Development

**English** · [简体中文](development.zh-Hans.md)

## Build and run

Use Python 3. To match [CI](../scripts/lib/release/ci_prepare.py), use Xcode 27+, macOS SDK 27+ and Swift 6.4+. The app targets macOS 14 and later. Run commands from the repository root unless noted.

```sh
./scripts/app.py run
```

`run` builds and launches `dist/dev/BigBang.app` with SwiftPM, using Debug, the native architecture and automatic signing. It restarts the development app after a successful build. Quit any copy with the same bundle ID running from another path. Pass app arguments after `--`. Codex Run uses this command.

To build without launching, use `./scripts/app.py build`. To debug in Xcode, open [BigBang.xcodeproj](../BigBang.xcodeproj) and select the **BigBang** scheme. Xcode defaults to the local [Swift package](../Package.swift) and ad-hoc signing. See [Releasing](releasing.md) for Universal packages, signing and release previews.

## Product checks

Run `./scripts/app.py test` for offline Swift and script tests, including networking checks outside the Xcode scheme. For native interactions, use the [acceptance runner](../Tests/Tools/acceptance.py) on a visible Mac desktop. Choose the smallest group or case that covers the change.

```sh
./Tests/Tools/acceptance.py
./Tests/Tools/acceptance.py notes --app dist/dev/BigBang.app
./Tests/Tools/acceptance.py input --app dist/dev/BigBang.app
```

The first command builds and runs `quick`. The next two use `--app` to run a group or a single case against an existing build. Omit the flag to rebuild after code changes.

| Group | Cases | Coverage |
| --- | --- | --- |
| `quick` | `reading` | Preset search, source, tabs, follow-up scope and retry recovery without clipboard writes or model requests |
| `notes` | `transport`, `switch` | Both API formats against a loopback server, branches, shared requests, preset switching, cancellation and errors |
| `rendering` | `markdown`, `layout`, `streaming` | WebKit rendering, images, light and dark layouts, scrolling and selection |
| `settings` | `localization`, `settings-input` | [Language changes](localization.md), input method composition, shortcuts, focus, presets and clipboard restoration |
| `selection` | `search`, `shortcut`, `menu`, `notes-selection`, `input` | External apps, note selections, secure fields, clipboard fallback, editing and retry |

Keep the keyboard and pointer idle during `settings` and `selection`. The `settings-input` case temporarily uses the system clipboard and registers shortcuts. The `selection` group uses a disposable pasteboard and needs a signed build with Accessibility and event posting authorized. Use isolated preferences and synthetic credentials. Fixtures must never contact live models or change login items.

The runner prints a fresh directory containing `summary.json`, case logs, reports and any screenshots. On failure, rerun the case with the printed command. Ctrl-C lets the active native case clean up before stopping. The `all` option runs the four detailed groups, which already cover `quick`.

## Code guide

### Selection and automatic submission

Menu, shortcut and search actions use [PresetInvocation](../Sources/BigBang/PresetInvocation.swift) to resolve presets by UUID. [AppDelegate](../Sources/BigBang/AppDelegate.swift) opens a blank editor for Direct Input. During selection capture, keep notes nonactivating so the source retains keyboard focus. A note can own the selection even when another app is frontmost.

- [AXSelection](../Sources/BigBangSelection/AXSelection.swift) checks the focused control. Ordinary ranges count UTF-16 units. WebKit markers can omit generated list labels. If the reported selections conflict, skip both Copy and automatic submission.
- [SelectionCopyTransaction](../Sources/BigBangSelection/SelectionCopyTransaction.swift) waits for shortcut release and saves every clipboard item and format in order. Preserve cleanup on cancellation and quit. The change count cannot identify the writer, so copied text always needs review.
- Check the source, destination, credential revision and preset before and after asynchronous key lookup. Cancel if focus or selection changes. Keep a draft if the destination or instructions change. Never submit while the input method is composing text.

### Requests and results

- [StickyModel](../Sources/BigBang/StickyWindow.swift) keeps the original input for display, edits and retry. Enforce the 100,000-byte UTF-8 limit before [NoteInput](../Sources/BigBangCore/NoteInput.swift) cleans user text for the model.
- [FollowUpInput](../Sources/BigBangCore/FollowUpInput.swift) stores one branch’s history. Only a verified snapshot with its original preset and instructions can supply assistant messages. Pasted JSON stays user input.
- [ModelRequest](../Sources/BigBangNetworking/ModelRequest.swift) separates instructions from user text. [SSETransport](../Sources/BigBangNetworking/SSETransport.swift) restricts redirects to same-origin POSTs. [ProtocolStreamDecoder](../Sources/BigBangNetworking/ProtocolStreamDecoder.swift) requires explicit completion. EOF or a lone `[DONE]` cannot validate a partial answer.
- [NoteReading](../Sources/BigBang/NoteReading.swift) manages tabs and retry recovery. [ModelCache](../Sources/BigBangNetworking/ModelCache.swift) manages request reuse. A retry starts fresh. Cancel a shared stream only when its last reader leaves.

See the [Markdown renderer](../tools/markdown/README.md) for the WebKit bridge and asset rebuilds. Swift builds use committed resources. The [icon generator](../tools/make-icon.swift) produces artwork for `iconutil`.

## Diagnostics

Use synthetic text and a fresh absolute `--report` path for each run. [LaunchMode](../Sources/BigBang/main.swift) rejects mixed modes and existing reports.

### Check selection in another app

Launch the signed app with these arguments, substituting the source process ID and absolute paths.

```text
--selection-test --selection-fixture /absolute/path/expected.txt --target-pid PID --no-copy-fallback --report /absolute/path/report.json
```

Wait for `ready` and `trusted`, focus the source document, select the exact fixture text and press ⌃⌥9. Check `success`, `sourceStillCurrent` and `disposition`. This sends no model request. Omitting `--no-copy-fallback` permits a temporary copy and can record fixture clipboard metadata.

### Check Keychain access across builds

The [signing check](../Tests/Tools/verify-keychain-continuity.sh) uses synthetic Keychain items and requires a Developer ID certificate. Set `KEYCHAIN_CONTINUITY_REPORT_DIR` to a fresh directory.

### Test the live API

**Get explicit permission** to read the saved Keychain key and contact the configured service before running this [diagnostic](../Sources/BigBang/LiveAPIDiagnostic.swift). It requires a Release build signed with the app’s Developer ID. It sends a fixed probe through each API type and reports status and timings without response text or credentials.

```sh
./scripts/app.py build --configuration release --sign developer-id
mkdir -p TestResults
report_dir=$(mktemp -d "$PWD/TestResults/live-api.XXXXXX")
open -n -W "$PWD/dist/dev/BigBang.app" --args --diagnose-live-api \
  --report "$report_dir/report.json"
```

## Shared tooling

Keep product behavior, translations, tests and [app configuration](../macos-app.json) here. Edit shared scripts, workflows and the Swift helpers listed under `shared` in the [macos-app-tooling template](https://github.com/mayflies-app/macos-app-tooling/tree/main/templates/macos-app#shared-maintenance).

Run these commands from the tooling repository root. Replace `APP_CHECKOUT` with the path to this app checkout. Review local and staged changes before applying, since synchronization replaces files. Inspect both repositories’ diffs afterward.

```sh
python3 -B scripts/sync_apps.py --check APP_CHECKOUT
python3 -B scripts/sync_apps.py --apply APP_CHECKOUT
```
