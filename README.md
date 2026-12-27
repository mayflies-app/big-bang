# Big Bang

Process selected text with configurable AI prompts from the macOS menu bar. Results stream into temporary desktop notes.

## Features

- Translate, explain or summarize selected text, or open Assistant for quick input.
- Search presets by name. Customize their prompts, optional shortcuts, model and input method.
- Compare the original input with multiple results, then ask a question using just the material you choose.
- Select and copy results, stop or retry a request, pin notes and chain another preset from a note's selection.
- Render Markdown, tables, code, math and Mermaid diagrams with bundled resources.
- Use English or Simplified Chinese and optionally launch at login.

## Requirements

macOS 14 or later, on Apple Silicon or Intel. Text selection requires Accessibility permission. Model requests require a configured HTTP(S) service; the default OpenAI endpoint requires an API key.

## Installation

Build and run from a source checkout:

```sh
./scripts/app.py build
./scripts/app.py run
```

The app bundle is named `BigBang.app`; its English display name is **Big Bang**. See [Development](docs/development.md) and [Releasing](docs/releasing.md).

## Usage

1. To use selection reading, allow Big Bang in **System Settings → Privacy & Security → Accessibility**. Follow any macOS instruction to relaunch after granting permission.
2. Open Settings and enter the service's API key, model, base URL and interface type. Changes save automatically after a short typing pause; switches and preset changes save immediately. Invalid settings retain the last valid configuration.
3. For presets that read selected text, select the text first. Click the Big Bang icon in the menu bar and choose a preset, or press its shortcut. With **Read via Clipboard** enabled, release any held keys and stay in the source app until copying finishes.

| Default shortcut | Preset |
| --- | --- |
| `⌃⌥1` | Translate |
| `⌃⌥2` | Explain |
| `⌃⌥3` | Summarize |
| <kbd>⌃⌥`</kbd> | Assistant (Direct Input) |

Choose **Search Presets…** from the menu bar, or assign a search shortcut in **General**. Type part of a name. Use ↑ and ↓ or Page Up and Page Down to move the ↩ indicator, then press Return to run that preset. Escape cancels. Presets with the same name are numbered in settings order. Search checks the focused control before opening and after dismissal. If it cannot confirm the same external control, use the input editor. Direct Input still skips selection capture.

Translate uses the app language as its target, switching to Simplified Chinese for mostly English input in English mode and to English for mostly Chinese input in Chinese mode. Explain and Summarize use the app language. Assistant opens a blank note and follows your request. Its default shortcut is Control + Option + backtick.

Upgrades remove the untouched Visualize preset and keep edited versions as custom presets. Assistant moves from Control + Option + 5 to the new shortcut if the old default was unchanged and the new combination is free. Language changes preserve custom instructions, names, order and shortcuts.

Turn on **Direct Input** for any preset in **Settings → Presets**. Running that preset opens a blank note with the input field focused and skips selection capture. Assistant has Direct Input on by default. Other presets start with it off. In selection mode, the note appears while Big Bang reads the selection. If no text can be captured, the note becomes a text editor. Choose a preset, type or paste your text, then click **Submit** or press **⌘Enter**. Return inserts a newline. Active input-method composition is never submitted. Blank input is not submitted. Input over 100 KB or a credential error keeps your draft available to correct and try again.

Selection capture follows keyboard focus, including nonactivating windows such as the preview opened from a screenshot thumbnail. Big Bang automatically processes verified selections from Accessibility or a note. For multiple ranges, it checks each part in document order, preserves the app's separators when it can verify them and otherwise joins the parts with line breaks.

Big Bang cancels capture if it detects a focus or selection change or an input method still composing text. Changes to the service, credentials or preset instructions during capture leave the text in a draft for review. If you switch to a Direct Input preset while capture is in progress, you also get a draft to review. Check the service and model shown below the text before submitting.

With **Read via Clipboard** enabled, Big Bang can send ⌘C to the focused control's application when direct reading fails. It saves the clipboard formats before copying and tries to restore them afterward on this Mac only. **Text captured this way always opens as a draft.** Check the text, then click **Submit** or press **⌘Enter**. Some editors copy a whole line when nothing is selected. Avoid copying elsewhere until capture finishes.

### Reading and follow-up

- Expand **Source** to check or copy the submitted input without interrupting generation. Collapse it to keep the note small. The reading bar shows which model produced the result. Hover over a shortened model name to see it in full.
- Pick another preset in the title to process the original input. This stops an unfinished response. With caching enabled, completed results become tabs. Reopening a tab restores its text, reading position and matching selection without a credential lookup or new request. Hover over a tab to see the original preset and model.
- **Retry** always requests a fresh answer using the latest available preset settings. With caching enabled, choose **Restore Previous Result** if a retry fails or you stop it. The previous answer stays available until the retry succeeds.
- Each note can keep up to seven previous results totaling 4 MiB, including the answer saved during a retry. At the limit, remove a previous result in **More** or by right-clicking its tab. You can also discard the current result for that switch or retry.
- In **More**, process the full result as Markdown in a new note, or select rendered result text to review it in a new draft. Direct Input and Assistant targets always open a draft from these actions. The existing selection shortcuts and menu commands still work.
- Click **Follow-up** on a completed result. Choose the original input, current Markdown, both or a selected passage. When you select text first, check the passage shown above your question. Check the service and global model, then press ⌘Enter or choose **Ask in New Note**. If you change the service, model or key in Settings while writing, review the draft and submit again.
- Ask again without a selection to continue the current branch. **View context** shows the initial material and earlier questions and answers that will be sent. **Edit Question** changes only the latest question.
- Click the turn number to see **Conversation Branches**. Hover for the full question. A pair of overlapping windows marks an open note. Click its question to bring it forward, or use **Ask from here** to branch at that point. You can also choose an earlier turn in the question editor. Later turns and sibling branches stay out of the request.
- Choose **Initial material only** to start over from the same attachments. **Current answer only** or a selected passage starts a separate conversation. Selecting text makes that passage the default.
- The encoded material, earlier turns and new question must fit within 100 KB. If they exceed the limit, the draft stays open so you can shorten the question or choose less context. Closing a parent note preserves the history and order of its surviving branches. Closing a leaf removes it from the outline.

Click **Edit Input** beside Retry to return the note's latest submitted input to the text editor. This stops updates and shows the model currently assigned to the preset. If the destination has changed, review it before submitting again. Choose **Back to Result** to discard draft changes and restore the previous result, preset, reading position and text selection without another request. A cancelled request stays stopped. Returning also restores keyboard focus to the result unless you have moved focus elsewhere. Or edit the text, then click **Submit** or press **⌘Enter** to replace the result in the same note. Submitting an edit clears the old tabs. Subsequent retries use the edited input.

Escape dismisses the branch outline, cancels a follow-up or returns from an edit to the previous answer, discarding the draft. It can also dismiss an open notice. Otherwise, Escape closes the note. Use ⌘W to close the note directly. While composing text, the input method handles Escape first.

New answers open beside their parent when space allows. On crowded screens Big Bang tries to leave each title bar within reach. Drag a note to position it yourself. Switching to an unpinned answer hidden behind a pinned note brings it forward until it loses focus.

Notes grow with streaming text, then scroll when they reach the available height. Scrolling away from the bottom or selecting text pauses following. Click **Jump to Latest** to return to the bottom and resume following. The button stays above the text. The context menu also controls Follow Output. Stopping a request keeps its partial result and shows **Stopped** in the header. Retrying clears the notice. Copy Result copies the original Markdown. Closing a note clears its private results and stops delivery to that note. A shared request continues while another note is using it. Up to eight notes can stay open.

### Model service

Enter a base URL, including any service path prefix. The app appends the interface route:

| Base URL | Interface | Request route |
| --- | --- | --- |
| `https://api.openai.com/v1` | Responses | `/responses` |
| `https://gateway.example.com/proxy/openai/v1` | Chat Completions | `/chat/completions` |
| `http://127.0.0.1:11434/v1` | Chat Completions | `/chat/completions` |

These are configuration examples; compatibility depends on the service. Do not include credentials, query parameters, fragments or an operation route in the base URL. HTTPS uses system certificate validation; HTTP sends data without transport encryption. The default model is `gpt-4.1-mini`. An unauthenticated local service can be used after deleting the saved key.

The preset supplies the instructions. Your selection or typed input is sent separately as a user message. Translate, Explain and Summarize treat embedded instructions as source material. Assistant follows your request. When upgrading, only unchanged built-in prompts are refreshed.

Big Bang keeps the original text for **Source**, editing and retries. Before sending a selection, draft or follow-up, it trims stray whitespace, normalizes line endings, removes common invisible copy artifacts and terminal formatting, and reduces runs of blank lines to one. Paragraph breaks, Markdown hard breaks, code indentation and blank lines inside fenced code blocks are preserved. Put text in a fenced block when exact spacing matters. If the selected passage contains no usable text, select another passage or clear the selection to continue the conversation.

**Test Connection** sends a fixed short message with the global model and saved key to the configured service. This can incur a charge. It sends no preset or selection and bypasses the result cache and usage totals. You can cancel a test. Editing the settings or closing the window clears the previous test status. The configuration examples are available without making a request.

Each preset can specify a model ID on the same service. Leave the field empty to inherit the global model. There is no automatic failover to another model or service.

In **Settings → Model Service**, expand **Generation and Cache Options** to adjust how responses are generated.

- **Stream Output** shows text as it arrives. Turn it off for services that return a single JSON response.
- **Reasoning Effort** defaults to **Service Default**, which omits the parameter. Choose a level supported by the model. Higher levels can take longer and cost more.
- **Thinking** appears for custom Chat Completions endpoints that use the `thinking.type` extension. Leave it at **Service Default** unless your provider documents that extension. **Off** suppresses the effort parameter.

All presets follow the global settings by default. In **Settings → Presets**, turn on **Custom Reasoning** beside **Direct Input** to choose a separate effort and, where supported, Thinking mode. For example, choose **Off** for translation on a model supporting `none`, or set **Thinking** to **Off** on a service using that extension. Choose **medium** for explanation or summarization. **Service Default** omits the corresponding parameter. Turn off **Custom Reasoning** to follow the global settings again without losing your choices. Streaming remains global.

The app only follows redirects that keep the same protocol, host and port and preserve the POST request. If a redirect is blocked, enter the service’s final base URL. If a provider rejects a generation option, restore the service defaults and retry.

### Result reuse and model usage

In **Settings → Model Service**, expand **Generation and Cache Options** and find **Local Result Cache**.

- **This Note Only** (default) lets you switch back to a completed result in the same note. Closing the note clears its cache.
- **All Notes** reuses matching results even after the original note closes. If the same request is already running, a new note receives the text generated so far and follows the rest of the response. Stopping or closing one note leaves the others running.
- **Off** removes inactive tabs immediately, keeps the visible result and sends a new request each time. **Retry** always requests a fresh answer in every mode.

A **Cached** label means Big Bang reused a local result without contacting the model. This cache is separate from the tabs in an open note. It keeps up to 32 completed answers and 4 MiB of UTF-8 output in memory for up to 10 minutes. Reuse requires matching input after cleanup, instructions, endpoint, credentials and effective generation settings. A failed or stopped retry leaves the last successful answer eligible for the rest of its original lifetime. In **All Notes**, a matching note opened during a retry can join that retry.

**Usage Statistics** separates local hits, requests joined during generation and successful network requests. Three notes sharing one successful request count as two joins and one network request. Switch between **All Time** and **This Session** to check recent behavior without erasing totals. The server hit rate divides cached input tokens by input tokens with cache data. A dash means the provider supplied no usable reading. Timing averages cover successful network requests. **Clear Cache and Reset All Stats** clears both periods and the local request cache while leaving open tabs intact.

Big Bang requests [streaming usage](https://developers.openai.com/api/reference/resources/chat/subresources/completions/methods/create/) automatically for OpenAI Chat Completions. For other Chat Completions services with streaming enabled, turn on **Request Streaming Usage** only if the service supports `stream_options.include_usage`. Leave it off if the service already reports usage. If the provider rejects that option, turn it off and retry.

**Optimize Prompt Caching** is off by default. When you switch between the original Translate, Explain and Summarize instructions on the same text, Big Bang can put the shared rules and text first and change only the last line. It works with both APIs, including compatible endpoints. The default threshold is 4,096 UTF-8 bytes after cleanup. Assistant, modified instructions, custom presets and material containing the reserved task marker keep the ordinary format.

- **Include short text** is a separate opt-in. Extra instructions can cost more even on a cache hit. Compare token use on your usual tasks before keeping it on.
- Follow-ups send the chosen material once, then append questions and answers in order. Related branches share the same prefix up to the fork. Longer conversations send more input tokens. In **All Notes**, repeating a question on the same path can reuse the full result when its settings also match.
- With optimization enabled, eligible long requests to the official OpenAI endpoint use a fixed routing label. Supported models can also use cache breakpoints after the material and before new questions. Other endpoints receive ordinary messages. No warm-up requests are sent.

Reuse, pricing and response quality depend on the service and model. See [OpenAI prompt caching](https://developers.openai.com/api/docs/guides/prompt-caching/) and [DeepSeek context caching](https://api-docs.deepseek.com/guides/kv_cache/).

### Settings and appearance

Settings groups General, Model Service, Presets and Text Reading. Choose **简体中文** or **English** to update the interface immediately. Launch at Login reflects the system's actual state and offers a link to Login Items when approval is needed. Login launches stay in the menu bar.

If your settings are missing but an API key may still be in Keychain, Big Bang pauses requests and shortcuts. Enter the API base URL you trust with that key, then choose **Use This Address**. There is no settings file to back up in this case.

If Big Bang cannot read your settings, requests and shortcuts pause. If the settings came from a newer version, try opening them with that version first. To start over, choose **Recover Settings…** from the menu bar, enter the API base URL you trust, then choose **Back Up and Reset…** and save to a new file. Big Bang checks the backup before restoring default presets and options. The existing Keychain key will be used with the address you enter. Cancel to leave your settings untouched.

Scroll through **Presets** with the pointer over any unfocused prompt. To scroll inside a long prompt, click it and start scrolling there. At the top or bottom, keep scrolling to move the page. Short prompts always scroll the page.

You can delete the last preset or choose **Clear All** and confirm. An empty list stays empty after relaunch and releases all preset shortcuts. Undo the clear before adding or restoring presets or quitting the app. **Restore Defaults** adds missing built-ins without replacing existing edits.

Deleting a preset shows **Undo Delete**, which restores the most recently deleted preset's content, shortcut and position. The notice stays until dismissed, undone or replaced by another deletion; it is not retained after quitting the app. New presets start without a shortcut. Record one or use the clear button or Delete while recording to remove it. Restoring a missing default leaves its shortcut unset if the combination is taken. Existing bindings and IDs are preserved.

Notes use native Liquid Glass on macOS 26 and later, with a system material fallback on older versions or with Reduce Transparency enabled. Preview Note is an offline UI demonstration.

## Privacy

Selected text and prompts are sent to the configured model service. API keys are stored in Keychain; notes remain in memory. Bundled rendering works offline. Remote images are blocked by default. Enabling them under **More** for a note or opening links can contact external services. See [Privacy](docs/privacy.md).

## Development

Run `./scripts/app.py test` for offline checks or `./Tests/Tools/acceptance.py` for a quick desktop check. Pass `--app dist/dev/BigBang.app` to reuse a build. See [Development](docs/development.md) for the native test groups, Xcode workflow and Markdown tools.

## Contributing

See [Contributing](CONTRIBUTING.md). Maintained by [Mayflies](https://github.com/mayflies-app); optional support is available through [GitHub Sponsors](https://github.com/sponsors/nshcr).

## License

[MIT](LICENSE).
