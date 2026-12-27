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

Run `./scripts/app.py test` for offline Swift tests and the isolated script checks. They use synthetic data and local fixtures, with no visible windows. For a visible macOS desktop, choose the smallest relevant group.

```sh
./Tests/Tools/acceptance.py
./Tests/Tools/acceptance.py notes --app dist/dev/BigBang.app
./Tests/Tools/acceptance.py input --app dist/dev/BigBang.app
```

The first command builds once with `./scripts/app.py build` into `dist/acceptance-dev` and runs **quick**. The other commands run a group and a single case against an existing build. Every group and case accepts `--app`. Use a current build. Only the required fixtures are prepared.

| Group | Cases | What it exercises |
| --- | --- | --- |
| `quick` (default) | `reading` | Native preset search, source, tabs, reading position, follow-up scope and retry recovery. No model requests, system shortcuts or clipboard writes. |
| `notes` | `transport`, `switch` | Reading checks plus the connection button, multi-turn branches, exact request bodies for both APIs, switching, cancellation, errors and shared requests against a loopback server. |
| `rendering` | `markdown`, `layout`, `streaming` | WebKit Markdown, image policy, light and dark layouts, streaming, scrolling and selection. |
| `settings` | `localization`, `settings-input` | [Bilingual UI](localization.md), native editing and marked text, shortcut recording, preset recovery, focus and clipboard restoration. |
| `selection` | `search`, `shortcut`, `menu`, `notes-selection`, `input` | External selection via search, menu and hotkey, manual input, focus changes, secure fields and clipboard fallback. |
| `all` | The four detailed groups | Runs each case in sequence. The detailed cases already cover quick. Reserve this for changes spanning the product. |

The runner prints a fresh `dist/acceptance-<group>-…` directory, writes a timed `summary.json` and stops at the first failed process or report. Each case keeps its own log and report. UI cases also retain screenshots where available. Ctrl-C during a native case lets that case finish cleanup before the runner stops. After a fix, use the printed command to rerun just the failed case. Omit `--app` to rebuild if the binary has changed.

Keep the keyboard and pointer idle during **settings** and **selection**. Only `settings-input` uses the general pasteboard for native copy, cut and paste. The repeated composition cases use a 65 ms in-memory save delay. The fixture reloads the saved prompt in a fresh editor with the production 300 ms delay before testing focus, navigation and close. Native wheel events use controlled timestamps between gestures. Events inside a trackpad gesture stay separated so AppKit can display the movement. The fixture preserves every readable format in order, restores before waiting for autosave and leaves detected external writes alone. It registers temporary Control-Option-Shift-Command shortcuts and records whether physical event posting was available. Input method tests exercise native marked text, without driving a third-party candidate panel.

**Selection** requires a signed build with Accessibility and event posting already authorized. The external text view receives a real copy shortcut and writes its selection to a disposable pasteboard shared with the test process. It deliberately stays busy for 105 ms. The test checks both items, their format order and bytes after restoration, and verifies the general pasteboard did not change. Note and Markdown copy checks use their own pasteboards too. Fixtures use synthetic credentials or no key, never a live service or real login item changes.

`input` runs both manual submission and edit / return / retry against loopback. The runner verifies five requests per protocol, including the cleaned UTF-8 bytes, instructions and order. The editor and retry checks compare the original bytes separately. A full manual-input run requires the external fixture and a loopback URL. Use `acceptance.py input` to supply both.

### Launch and settings isolation

`main.swift` validates the launch mode before AppKit starts. Each diagnostic or native test needs a single `--report` pointing to a fresh absolute path. Native verification in `AppDelegate+Verification.swift` uses in-memory preferences and synthetic credentials. The live diagnostic is a separate, explicit mode.

`ConfigurationArchive.swift` handles historical preset tags and compares bundled defaults byte for byte. Preserve edited entries, shortcuts and UUIDs when changing the catalog. An unreadable or unsupported configuration blocks normal actions until a compatible app can open it or the user supplies a trusted endpoint and saves a verified backup. The backup contains only the original `configuration` value. A saved profile requires an explicit endpoint. If the profile is absent, normal startup checks for a Keychain item using metadata only. A possible remaining key requires confirmation of a trusted endpoint, with no backup step. Fixtures use isolated stores and simulated credentials.

### Selection and automatic submission

Menu bar items and global shortcuts run the same preset action. To add an entry point, bind it in `bindPresetActions` and emit a `PresetInvocation` with the saved UUID. The execution path resolves the current preset and ignores deleted IDs. Only an actual key press supplies a release signal. Direct Input opens a focused editor without reading the selection. In selection mode, the action snapshots the model configuration and credential revision. For an external selection, the AX worker starts before the note is constructed. The first batch checks the control's role, subrole, window, reported focus and marked text. Only then does the reader request selection attributes. An unsupported optional attribute is expected. Failed selection queries and malformed ranges allow manual input only while the source remains current. A control that lacks selection APIs can still use the configured copy fallback.

`NSWorkspace` tracks application switches. A temporary `AXObserver` watches the source process for changes to the focused window, control or selection and for destruction of the control. A notification invalidates this capture even if the original selection returns. Some controls omit notifications, so the reader rechecks the focused element, available window, ranges or marker and exact UTF-8 text. Web text markers work by capability. The reader stays on the focused control and never requests its complete value.

An element read that returns `cannotComplete` gets one retry within the original deadline. A timeout in the initial window or focus slot allows manual input only after checking the target again. Failed composition checks or a lost source still cancel capture.

The system focus determines which evidence is usable. A web document that the system identifies as focused in a window can still report `AXFocused=false`. The reader requests its selected marker even when ordinary selected text is present. When a document or its non-editable descendant exposes a single selection through both APIs, any nonempty direct text must agree with the marker text, including when `AXFocused=true`. If the marker cannot prove the selection and the same document remains focused, the note stays open for manual input without copying or sending text. A change to the active source still cancels delivery.

WebKit can include generated list labels in rendered text while excluding them from the marker length. A focused part of the page can expose the same document selection as the web area. For a non-editable descendant the reader verifies distinct `AXStartTextMarker` and `AXEndTextMarker` values on that element at capture and revalidation. It never reads the document body. A longer rendering requires document evidence, no positive ordinary range, a positive-length marker with distinct endpoints and byte-identical plain and attributed text. An unreadable or conflicting document marker opens manual input without simulating Copy. The reader preserves the entire rendering and checks the same marker, length and text again before submission. Ordinary text ranges still require an exact UTF-16 length match.

The automatic path rechecks the model, endpoint, credential revision and relevant preset settings before and after asynchronous credential lookup. A changed destination or prompt opens a review draft. Renaming a preset and explicitly switching to another unchanged selection preset are allowed. Switching into Direct Input keeps the text for review, including during credential lookup. The note path reads the current WebKit selection again after credential lookup. Closing a note or taking over input drops the source observation while a pending credential lookup finishes.

Accessibility reads can finish while a shortcut is held. Only the copy fallback waits for the triggering shortcut’s Carbon release event and checks its physical key. A missing event falls back to bounded key-state checks. Menu actions skip the shortcut wait. Both paths check for held modifiers before copying. The reader materializes the original pasteboard items and formats on a worker, preserving their order, then rechecks focus, selection and pasteboard version before posting a targeted copy. An empty board can precede an editor’s text. A stable, populated board without text ends the attempt so a later write cannot be claimed and overwritten. Cancellation and normal quit allow a posted copy to finish cleanup. The result opens for review because the [pasteboard change count](https://developer.apple.com/documentation/appkit/nspasteboard/changecount) cannot identify the process that wrote it.

The marker and restoration both use [currentHostOnly](https://developer.apple.com/documentation/appkit/nspasteboard/contentsoptions/currenthostonly). The saved formats do not reveal the original sharing policy. The reader checks the version returned by prepareForNewContents before writing. This narrows the race with other writers but cannot make the check and write atomic.

Run `./Tests/Tools/acceptance.py selection --app dist/dev/BigBang.app` to build the external fixture once and exercise all three entry points. Each sends the same owned selection and preset to loopback exactly once with clipboard fallback disabled. The menu case uses AppKit’s `performActionForItem(at:)`. Separate cases cover clipboard review, multiple ranges, a secure field, a transient selection change, a nonactivating panel and a change during credential lookup.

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

Both protocols use Foundation to encode the request fields in `ModelRequest.urlRequest()`. The app and its Swift tests have no external package dependencies. Responses sends the preset as `instructions` and sets `store: false`. It uses string `input` for ordinary requests and a message array for conversations or explicit content blocks. Chat Completions puts the instructions first, using `system` for compatible services and `developer` for recognized modern OpenAI models on the official host. Both APIs keep user input out of those instructions.

Keep the source unchanged through capture, revalidation, review and editing. Check the 100,000-byte raw limit even if cleanup would make the text shorter. `NoteInput.hasContent` rejects empty or invisible input before credential lookup. For a rendered result, only a collapsed DOM range can default to the whole result or branch. An unmapped or blank selection requires a new selection.

`NoteInput.modelText` prepares user fields before request encoding. It preserves internal spacing, Unicode joiners in emoji and multilingual text, and literal whitespace in fenced code. Clean follow-up attachments and questions individually before escaping them. Keep the preset instructions and previous assistant messages byte-identical. Use the transmitted text for the local key, reserved marker detection, document threshold and cache block offsets. The `transport` fixture checks automatic capture and retry, rejects non-text ranges, and repeats a question with extra whitespace and invisible characters without another POST.

For both APIs, optional prefix sharing builds the translation, explanation and summary table from the bundled localized rules. The single-turn instruction appears once. Only the final task selector changes. The default minimum of 4,096 UTF-8 bytes limits overhead. Shorter documents require a second opt-in. Edited prompts, custom presets, Assistant and case- or width-insensitive matches for the reserved marker use ordinary requests.

The first follow-up encodes only the selected fields, in attachment order, then the question. Each continuation appends the exact assistant answer and a user JSON message containing the new question. Forking takes a prefix of completed turns. `FollowUpInput` also keeps a flat snapshot for editing, retry and the 100,000-byte input check. Only the original follow-up preset ID, exact prompt and byte-identical snapshot enable role-separated history. Pasted JSON and other presets remain single user inputs.

The branch outline uses local answer IDs and weak window references. Descendants own their chosen path, including the creation order of each answer. Closing an ancestor preserves the order of the remaining branches and keeps the ancestor available as a fork point. A retry gets a new answer ID. Restoring an earlier result also restores its identity, order and destination. Neither window IDs nor branch IDs enter requests or result cache keys. The loopback fixture compares every role and message, checks sibling isolation and a narrower selection, then verifies that repeating a branch in All Notes mode produces no additional POST.

The same `transport` case opens notes at the same screen corner, closes one and reuses the space. Its report includes the actual window frames. It checks sibling order after closing a parent, title visibility while expanding and collapsing the composer, and window stacking when navigating to an unpinned answer behind the branch outline. `NotePlacementTests` exercises crowded and negative-coordinate displays without requiring a second physical monitor.

With optimization on, only the official OpenAI endpoint receives a fixed `prompt_cache_key` for eligible long prefixes. Previously completed turns count toward the threshold even when the initial selection is short. Models in `supportsExplicitCaching` can mark the end of the initial material and the fixed opening of later user messages after at least 4,096 more UTF-8 bytes. Keep the first eligible breakpoint and the two most recent ones, preserving older block boundaries. Assistant answers stay whole. The local size rule does not imply that the provider's token minimum was met. Do not prewarm requests or add padding.

The note checks credentials and validates the request before local reuse. In All Notes mode, matching requests share one ModelStream. Each note has an independent subscription. The last cancellation closes the connection. During retry, new subscribers follow the latest generation. Earlier readers keep their streams, which can no longer write results. Failure or cancellation exposes the previous successful answer only within its original expiry and eviction budget. A successful replacement evicts that answer even if the new output exceeds 4 MiB. Reset retires in-flight results from reuse while preserving delivery to existing readers.

ModelCache hashes the normalized destination, credential and sorted generation payload, including exact UTF-8 text. Stream usage flags, UI language and controls with no effect on the payload do not fragment the cache. Endpoint, protocol, credential and scope changes invalidate reuse. The effective model is part of the payload, so changing the global model preserves unrelated overrides. Previous tabs in NoteReading belong to the window and restore without a cache lookup. A retry keeps the last completed answer within the seven-result, 4 MiB budget until the new answer succeeds. A fresh document ID prevents a late selection event from applying to a different result with identical text. The **notes** group compares actual loopback requests with the UI actions, including cancellation and returning to a saved answer.

Each note constructs a request from its active preset. With Custom Reasoning enabled, the request uses the preset’s effort and Thinking mode together, leaving the saved service configuration intact. The override is off for new and legacy presets. Retry, edited submissions and preset switches resolve the latest preset by UUID, retaining the note’s snapshot if the preset has been deleted.

An explicit effort maps to `reasoning.effort` for Responses or `reasoning_effort` for Chat Completions. Custom Chat endpoints can additionally opt into `thinking.type`. Disabled thinking suppresses effort, and effort `none` prevents explicit thinking enablement. Responses keeps the 4,096-token limit for default and `none` requests. Explicit positive effort uses the service budget so hidden reasoning can share the output allowance. Chat leaves the budget to the service.

Both API modes use the same per-request URLSession transport. Redirects must keep POST and the original scheme, host and effective port, with no credentials in the URL. Sessions are ephemeral, with cookies, URL caches and credential storage disabled. Cancellation targets an already-created URLSessionDataTask; the session is invalidated after the task finishes. The shared decoder accepts CR, LF and CRLF, fragmented UTF-8/BOM and multiline data, with 2 MB limits on lines and events and a 64 KiB HTTP error-body limit. Non-streaming requests buffer up to 2 MB of JSON and require a successful transport finish before decoding. The inactivity timeout is 60 seconds for ordinary streams and 180 seconds for explicit reasoning or non-streaming requests.

Usage decoding prefers the matching protocol’s input count and detail fields. The Chat decoder accepts DeepSeek hit counts and can infer hits from input minus misses. Contradictory valid readings leave the request out of both sides of the hit-rate calculation. Missing cache readings never count as zero. Persist only the cumulative aggregate. Compute the current session independently and discard it on exit.

Protocol adapters interpret displayed text, refusals, optional token counts and terminal events. Usage is collected from successful JSON responses and terminal stream events. Streaming Chat requests to the official OpenAI API automatically include `stream_options.include_usage`. Other Chat endpoints can opt in. When usage was requested but missing at a normal stop, the stream accepts an optional empty-choices usage chunk for up to 400 ms. Missing or malformed metadata does not invalidate a successful stop. Ordinary streams without this option still close immediately at the finish reason. Responses does not require optional usage metadata or decode reasoning items. Chat Completions consumes choice zero and requires a normal stop reason. Both retain ordered events, safe errors and explicit successful completion; EOF or a standalone `[DONE]` cannot turn a truncated result into success. A reasoning-only response fails if no visible answer or refusal arrives.

### Resource Tools

- `tools/markdown/`: `npm ci`, `npm test`, `npm run build`; see its [README](../tools/markdown/README.md). Ordinary app builds use committed resources and do not need Node.js.
- `tools/make-icon.swift`: icon generation, followed by `iconutil` to update the ICNS resource.
- `Tests/Tools/build-external-selection-fixture.sh`: isolated selection fixture.
- `Tests/Tools/verify-keychain-continuity.sh`: explicit Developer ID check using synthetic Keychain items; ordinary builds and tests do not invoke it.

When calling a low-level native runner directly, pass an absolute app path and a fresh output directory. Keep manual evidence in `TestResults/` or a temporary directory. A fixture result covers its scenario; separately check real permissions, login registration, input methods, hardware or live services when those behaviors are affected.
