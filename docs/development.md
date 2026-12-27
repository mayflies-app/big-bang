# Development

## Requirements

Use Xcode 27 or later, macOS SDK 27 or later, Swift 6.4 or later and Python 3. The deployment minimum is macOS 14.0. Run commands from the repository root.

## Command-Line Workflow

```sh
./scripts/app.py build
./scripts/app.py run
./scripts/app.py test
./scripts/app.py package
./scripts/app.py release --dry-run
```

Build and Run default to Debug, the native architecture and automatic signing. The bundle is `dist/dev/BigBang.app`. Codex Run uses `./scripts/app.py run`; it builds, normally stops the same development app and launches its replacement. Another running path with the same identity blocks Run. A build failure leaves the running app intact.

Pass app arguments after `--`. `macos-app.json` declares identity, resources and build settings; `VERSION` supplies the marketing version. The shared CLI uses SwiftPM for builds and tests. Package defaults to Release, Universal and ad-hoc signing under `dist/release/universal/`; see [Releasing](releasing.md) for Developer ID options. `release --dry-run` displays the release plan without building or contacting Apple or GitHub.

Shared scripts, workflows, and declared design and localization helpers are maintained in `macos-app-tooling/templates/macos-app`. The `shared` object in this repository's `macos-app.json` declares helper destinations relative to this repository. Update shared implementation in macos-app-tooling, then run from its checkout root:

```sh
python3 -B scripts/sync_apps.py --check APP_CHECKOUT
python3 -B scripts/sync_apps.py --apply APP_CHECKOUT
```

Replace `APP_CHECKOUT` with this app's checkout directory; multiple explicit checkout arguments are accepted. The check is read-only; apply copies shared files. Review local and staged changes before applying and inspect the resulting diff. Checkouts can live in any directory: do not commit host-specific paths or a workspace layout. App configuration, translations, product behavior and targeted checks stay in this repository. Follow [Shared Maintenance](https://github.com/mayflies-app/macos-app-tooling/tree/main/templates/macos-app#shared-maintenance) for validation scope.

## Xcode Workflow

Open `BigBang.xcodeproj` and select the `BigBang` scheme for Build, Run, Debug or Archive. The native app target consumes the local Swift package libraries. Xcode and the CLI use the same product identity and bundled resources. The app and the Core and Selection test targets follow their Swift source folders automatically. Use `./scripts/app.py test` for the complete offline suite, including networking and script checks.

Debug and Release use ad-hoc signing by default and do not require an Apple Developer team. Hardened Runtime remains enabled. For Developer ID distribution, explicitly select your signing identity and team in Xcode, or use the command-line and CI workflow in [Releasing](releasing.md).

## Product Checks

`./scripts/app.py test` runs Swift tests for configuration, presets, streaming, selection and clipboard behavior, followed by the offline native-wrapper contract checks in `Tests/Tools/test-verify-native.sh`. These checks use an isolated fake app and helper without opening the GUI. `macos-app.json` lists the additional checks in `testScripts`.

Native checks cover settings input, note layout and preset switching. For a prebuilt bundle:

```sh
bash Tests/Tools/verify_native.sh --app "$PWD/dist/dev/BigBang.app" \
  --output /private/tmp/bigbang-settings --appearance standard
```

The targeted runner writes fresh reports and logs without changing user settings, reading Keychain, calling a model or registering login items. The settings-input case also checks window close, recorder cancellation, undo/redo, select-all and copy/cut/paste through native key events. Clipboard editing preserves and restores every available clipboard format; if another application writes meanwhile, its new clipboard is retained and the restoration check fails. It temporarily registers Control-Option-Shift-Command digit shortcuts to verify preset dispatch and reordered mappings; physical event injection runs only when event-posting access is already available, as recorded in the report. Use the common `test` command for offline coverage and select only the native cases needed for the change. Selection, native input methods and real clipboard behavior require a visible desktop and coordinated focus.

For the shared bilingual UI check, run `./scripts/app.py test --native --case localization --app /Applications/BigBang.app --output /private/tmp/big-bang-localization --timeout-seconds 90`. This invokes the existing product runner with a prebuilt bundle; it does not build or sign. See [Localization](localization.md) for coverage and restoration behavior.

### Selection and automatic submission

Menu bar items and global shortcuts run the same preset action. To add an entry point, bind it in `bindPresetActions` and emit a `PresetInvocation` with the saved UUID. The execution path resolves the current preset and ignores deleted IDs. Only an actual key press supplies a release signal. Direct Input opens a focused editor without reading the selection. In selection mode, the action snapshots the model configuration and credential revision. For an external selection, the AX worker starts before the note is constructed. The first batch checks the control's role, subrole, window, reported focus and marked text. Only then does the reader request selection attributes. An unsupported optional attribute is expected. Failed selection queries and malformed ranges allow manual input only while the source remains current. A control that lacks selection APIs can still use the configured copy fallback.

`NSWorkspace` tracks application switches. A temporary `AXObserver` watches the source process for changes to the focused window, control or selection and for destruction of the control. A notification invalidates this capture even if the original selection returns. Some controls omit notifications, so the reader rechecks the focused element, available window, ranges or marker and exact UTF-8 text. Web text markers work by capability. The reader stays on the focused control and never requests its complete value.

An element read that returns `cannotComplete` gets one retry within the original deadline. A timeout in the initial window or focus slot allows manual input only after checking the target again. Failed composition checks or a lost source still cancel capture.

The system focus determines which evidence is usable. A web document that the system identifies as focused in a window can still report `AXFocused=false`. The reader requests its selected marker even when ordinary selected text is present. When a document or its non-editable descendant exposes a single selection through both APIs, any nonempty direct text must agree with the marker text, including when `AXFocused=true`. If the marker cannot prove the selection and the same document remains focused, the note stays open for manual input without copying or sending text. A change to the active source still cancels delivery.

WebKit can include generated list labels in rendered text while excluding them from the marker length. A focused part of the page can expose the same document selection as the web area. For a non-editable descendant the reader verifies distinct `AXStartTextMarker` and `AXEndTextMarker` values on that element at capture and revalidation. It never reads the document body. A longer rendering requires document evidence, no positive ordinary range, a positive-length marker with distinct endpoints and byte-identical plain and attributed text. An unreadable or conflicting document marker opens manual input without simulating Copy. The reader preserves the entire rendering and checks the same marker, length and text again before submission. Ordinary text ranges still require an exact UTF-16 length match.

The automatic path rechecks the model, endpoint, credential revision and relevant preset settings before and after asynchronous credential lookup. A changed destination or prompt opens a review draft. Renaming a preset and explicitly switching to another unchanged preset are allowed. The note path reads the current WebKit selection again after credential lookup. Closing a note or taking over input drops the source observation while a pending credential lookup finishes.

Accessibility reads can finish while a shortcut is held. Only the copy fallback waits for the triggering shortcut’s Carbon release event and checks its physical key. A missing event falls back to bounded key-state checks. Menu actions skip the shortcut wait. Both paths check for held modifiers before copying. The reader materializes the original pasteboard items and formats on a worker, preserving their order, then rechecks focus, selection and pasteboard version before posting a targeted copy. An empty board can precede an editor’s text. A stable, populated board without text ends the attempt so a later write cannot be claimed and overwritten. Cancellation and normal quit allow a posted copy to finish cleanup. The result opens for review because the [pasteboard change count](https://developer.apple.com/documentation/appkit/nspasteboard/changecount) cannot identify the process that wrote it.

The marker and restoration both use [currentHostOnly](https://developer.apple.com/documentation/appkit/nspasteboard/contentsoptions/currenthostonly). The saved formats do not reveal the original sharing policy. The reader checks the version returned by prepareForNewContents before writing. This narrows the race with other writers but cannot make the check and write atomic.

After `./scripts/app.py test` and a signed app build, use a visible desktop with Accessibility and event posting already authorized for that build. Keep the keyboard, pointer and clipboard idle while the owned fixture windows run. These checks cover focus, manual review, ordinary and nonactivating controls, and the clipboard fallback. The transport check injects the selection and verifies one automatic request plus one explicit retry for each API mode. The last two commands send an owned fixture selection through the Carbon handler and the status menu action respectively. Each checks for exactly one HTTP request with the expected text and preset. The menu case uses AppKit’s `performActionForItem(at:)` and skips hotkey registration. All requests use a loopback server with test credentials or no credential.

```sh
mkdir -p TestResults
out="$(mktemp -d "$PWD/TestResults/selection.XXXXXX")"
fixture="$(Tests/Tools/build-external-selection-fixture.sh)"
app="$PWD/dist/dev/BigBang.app"
runner=".build/app/debug/$(uname -m)/out/Products/Debug/BigBangFixture"
open -n -W "$app" --args --sticky-input-test --capture-focus-only \
  --fixture-app "$fixture" --report "$out/capture.json"
open -n -W "$app" --args --sticky-selection-test \
  --fixture-app "$fixture" --report "$out/notes.json"
"$runner" --app "$app/Contents/MacOS/BigBang" --report "$out/transport.json"
"$runner" --app "$app/Contents/MacOS/BigBang" --selection-fixture "$fixture" --report "$out/loopback.json"
"$runner" --app "$app/Contents/MacOS/BigBang" --selection-fixture "$fixture" --via-menu --report "$out/menu.json"
```

Check `passed` in all five reports. Rebuild the external fixture when its source changes. It covers multiple ranges, a secure field and a transient selection change that returns to the original range. The notes case checks Carbon release, reselection during credential lookup, direct input and marked text. Without `--fixture-app`, the capture-focus case uses only injected selections and owned notes. The clipboard case briefly uses the general pasteboard and skips copying if its snapshot is incomplete. Each selection loopback case disables clipboard fallback and only forwards the exact fixture text.

For an individual app, open a disposable document with known text. Launch the signed app with `--selection-test --selection-fixture /absolute/path/expected.txt --target-pid PID --no-copy-fallback --report /absolute/path/report.json`. Wait for `ready` and `trusted` in the report, focus the document, select exactly the expected text, then press Control-Option-9. Check `success`, `sourceStillCurrent`, `disposition` and `millisecondsFromShortcut`. This diagnostic never submits a request. Omitting `--no-copy-fallback` permits a temporary copy. Use only synthetic text because the diagnostic can record the fixture's copy metadata.

### Explicit Live API Diagnosis

Only run this diagnostic with the user's authorization to read the saved Keychain credential and contact their configured service:

```sh
./scripts/app.py build --configuration release --sign developer-id
mkdir -p TestResults
report_dir=$(mktemp -d "$PWD/TestResults/live-api.XXXXXX")
open -n -W "$PWD/dist/dev/BigBang.app" --args --diagnose-live-api \
  --report "$report_dir/report.json"
```

The diagnostic requires a Developer ID Release app with the existing app identity. It reads the configured service and Keychain without changing them, then sends a fixed, non-sensitive probe through each of the two normal request paths. It bypasses the UI and shortcut registration. The version 2 report includes completion state, elapsed time, fragment counts, text length and probe-match checks. It omits credentials, headers, generated text, provider payloads and raw errors. Ordinary tests and native fixtures never invoke it.

### Request and response handling

Both protocols use Foundation to encode the request fields in `ModelRequest.urlRequest()`. The app and its Swift tests have no external package dependencies. Responses sends the preset as `instructions` and the original text as `input`, with `store: false`. Chat Completions sends two messages. The first uses `system` for compatible services and `developer` for recognized modern OpenAI models on the official host. Only the second message carries user input.

Both APIs support optional long-document prefix sharing on any endpoint. For unchanged translation, explanation and summary prompts, the privileged instructions list the three bundled tasks. Only the final task selector in the user input changes between tasks. Responses retains `store: false`. Chat retains the usual system or developer role. The official OpenAI endpoint also gets a stable `prompt_cache_key` for these requests, scoped to the instruction format version and language. No raw user text, credential or document digest goes into that key. Reserved markers in the input force the ordinary format. The 4,096-byte threshold is a heuristic to limit extra prompt overhead. Revisit it with measured token savings and output quality before widening eligibility.

The note checks credentials and validates the request before local reuse. In All Notes mode, matching requests share one ModelStream. Each note has an independent subscription. The last cancellation closes the connection. A retry starts a new generation without interrupting other readers. Resetting the cache retires in-flight results from reuse while preserving delivery to existing readers. A generation stops accepting new subscribers if its replay buffer exceeds 4 MiB.

ModelCache keys include exact UTF-8 content, service identity, credentials, effective preset settings, task and language. A retry bypasses the cache. The native preset-switch fixture compares actual loopback requests with UI actions, including a cancelled stream and a switch back to a completed result.

Each note constructs a request from its active preset. With Custom Reasoning enabled, the request uses the preset’s effort and Thinking mode together, leaving the saved service configuration intact. The override is off for new and legacy presets. Retry, edited submissions and preset switches resolve the latest preset by UUID, retaining the note’s snapshot if the preset has been deleted.

An explicit effort maps to `reasoning.effort` for Responses or `reasoning_effort` for Chat Completions. Custom Chat endpoints can additionally opt into `thinking.type`. Disabled thinking suppresses effort, and effort `none` prevents explicit thinking enablement. Responses keeps the 4,096-token limit for default and `none` requests. Explicit positive effort uses the service budget so hidden reasoning can share the output allowance. Chat leaves the budget to the service.

Both API modes use the same per-request URLSession transport. Redirects must keep POST and the original scheme, host and effective port, with no credentials in the URL. Sessions are ephemeral, with cookies, URL caches and credential storage disabled. Cancellation targets an already-created URLSessionDataTask; the session is invalidated after the task finishes. The shared decoder accepts CR, LF and CRLF, fragmented UTF-8/BOM and multiline data, with 2 MB limits on lines and events and a 64 KiB HTTP error-body limit. Non-streaming requests buffer up to 2 MB of JSON and require a successful transport finish before decoding. The inactivity timeout is 60 seconds for ordinary streams and 180 seconds for explicit reasoning or non-streaming requests.

Protocol adapters interpret displayed text, refusals, optional token counts and terminal events. Usage is collected from successful JSON responses and terminal stream events. Streaming Chat requests to the official OpenAI API automatically include `stream_options.include_usage`. Other Chat endpoints can opt in. When usage was requested but missing at a normal stop, the stream accepts an optional empty-choices usage chunk for up to 400 ms. Missing or malformed metadata does not invalidate a successful stop. Ordinary streams without this option still close immediately at the finish reason. Responses does not require optional usage metadata or decode reasoning items. Chat Completions consumes choice zero and requires a normal stop reason. Both retain ordered events, safe errors and explicit successful completion; EOF or a standalone `[DONE]` cannot turn a truncated result into success. A reasoning-only response fails if no visible answer or refusal arrives.

### Resource Tools

- `tools/markdown/`: `npm ci`, `npm test`, `npm run build`; see its [README](../tools/markdown/README.md). Ordinary app builds use committed resources and do not need Node.js.
- `tools/make-icon.swift`: icon generation, followed by `iconutil` to update the ICNS resource.
- `Tests/Tools/build-external-selection-fixture.sh`: isolated selection fixture.
- `Tests/Tools/verify-keychain-continuity.sh`: explicit Developer ID check using synthetic Keychain items; ordinary builds and tests do not invoke it.

Prebuilt native runners require an absolute app path and a new or empty output directory. Keep local output in `TestResults/` or a temporary directory. A fixture result covers its scenario; separately check real permissions, login registration, input methods, hardware or live services when those behaviors are affected.
