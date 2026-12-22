# Big Bang

Process selected text with configurable AI prompts from the macOS menu bar. Results stream into temporary desktop notes.

## Features

- Translate, explain or summarize selected text, or open Assistant for quick input.
- Add, rename and reorder presets. Customize prompts, shortcuts and how each preset opens a note.
- Switch the preset in an existing note to process its original input again.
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

Translate uses the app language as its target, switching to Simplified Chinese for mostly English input in English mode and to English for mostly Chinese input in Chinese mode. Explain and Summarize use the app language. Assistant opens a blank note and follows your request. Its default shortcut is Control + Option + backtick.

Upgrades remove the untouched Visualize preset and keep edited versions as custom presets. Assistant moves from Control + Option + 5 to the new shortcut if the old default was unchanged and the new combination is free. Language changes preserve custom instructions, names, order and shortcuts.

Turn on **Direct Input** for any preset in **Settings → Presets**. Running that preset opens a blank note with the input field focused and skips selection capture. Assistant has Direct Input on by default. Other presets start with it off. In selection mode, the note appears while Big Bang reads the selection. If no text can be captured, the note becomes a text editor. Choose a preset, type or paste your text, then click **Submit** or press **⌘Enter**. Return inserts a newline. Active input-method composition is never submitted. Blank input is not submitted. Input over 100 KB or a credential error keeps your draft available to correct and try again.

Selection capture follows keyboard focus, including nonactivating windows such as the preview opened from a screenshot thumbnail. Big Bang automatically processes verified selections from Accessibility or a note. For multiple ranges, it checks each part in document order, preserves the app's separators when it can verify them and otherwise joins the parts with line breaks.

Big Bang cancels capture if it detects a focus or selection change or an input method still composing text. Changes to the service, credentials or preset instructions during capture leave the text in a draft for review. You can still switch presets in the note.

With **Read via Clipboard** enabled, Big Bang can send ⌘C to the focused control's application when direct reading fails. It saves the clipboard formats before copying and tries to restore them afterward on this Mac only. **Text captured this way always opens as a draft.** Check the text, then click **Submit** or press **⌘Enter**. Some editors copy a whole line when nothing is selected. Avoid copying elsewhere until capture finishes.

Select a different preset in a note's title to replace its result using the same original input. The note stops receiving the previous response before processing the new preset. Retry uses the current preset and its latest saved prompt. To process part of a result in a new note, select it and run a preset with Direct Input off from the menu bar or with its shortcut.

Click **Edit Input** beside Retry to return the note's latest submitted input to the text editor. This stops updates to the note and keeps the current preset. Choose **Back to Result** to discard draft changes and restore the previous result, preset, reading position and text selection without another request; a cancelled request stays stopped. Returning also restores keyboard focus to the result unless you have moved focus elsewhere. Or edit the text, then click **Submit** or press **⌘Enter** to replace the result in the same note. Subsequent retries use the edited input.

Notes grow with streaming text, then scroll when they reach the available height. Scrolling away from the bottom or selecting text pauses following. Click **Jump to Latest** to return to the bottom and resume following; the context menu also controls Follow Output. Stopping a request keeps its partial result and shows **Stopped** in the header; retrying clears the notice. Copy Result copies the original Markdown. Closing a note clears its private results and stops delivery to that note. A shared request continues while another note is using it. Up to eight notes can stay open.

### Model service

Enter a base URL, including any service path prefix. The app appends the interface route:

| Base URL | Interface | Request route |
| --- | --- | --- |
| `https://api.openai.com/v1` | Responses | `/responses` |
| `https://gateway.example.com/proxy/openai/v1` | Chat Completions | `/chat/completions` |
| `http://127.0.0.1:11434/v1` | Chat Completions | `/chat/completions` |

These are configuration examples; compatibility depends on the service. Do not include credentials, query parameters, fragments or an operation route in the base URL. HTTPS uses system certificate validation; HTTP sends data without transport encryption. The default model is `gpt-4.1-mini`. An unauthenticated local service can be used after deleting the saved key.

The preset supplies the instructions. Your selection or typed input is sent separately as a user message, with whitespace and formatting preserved. Translate, Explain and Summarize treat embedded instructions as source material. Assistant follows your request. When upgrading, only unchanged built-in prompts are refreshed.

In **Settings → Model Service**, scroll below the API key to adjust how responses are generated.

- **Stream Output** shows text as it arrives. Turn it off for services that return a single JSON response.
- **Reasoning Effort** defaults to **Service Default**, which omits the parameter. Choose a level supported by the model. Higher levels can take longer and cost more.
- **Thinking** appears for custom Chat Completions endpoints that use the `thinking.type` extension. Leave it at **Service Default** unless your provider documents that extension. **Off** suppresses the effort parameter.

All presets follow the global settings by default. In **Settings → Presets**, turn on **Custom Reasoning** beside **Direct Input** to choose a separate effort and, where supported, Thinking mode. For example, choose **Off** for translation on a model supporting `none`, or set **Thinking** to **Off** on a service using that extension. Choose **medium** for explanation or summarization. **Service Default** omits the corresponding parameter. Turn off **Custom Reasoning** to follow the global settings again without losing your choices. Streaming remains global.

The app does not automatically resend a rejected request. If a provider rejects an option, restore the service defaults and retry.

### Result reuse and model usage

In **Settings → Model Service**, scroll below the generation options to **Local Result Cache**.

- **This Note Only** (default) lets you switch back to a completed result in the same note. Closing the note clears its cache.
- **All Notes** reuses matching results even after the original note closes. If the same request is already running, a new note receives the text generated so far and follows the rest of the response. Stopping or closing one note leaves the others running.
- **Off** sends a new request each time. **Retry** always requests a fresh answer in every mode.

A **Cached** label means Big Bang reused a local result without contacting the model. Results stay in memory for up to 10 minutes, with a combined limit of 32 entries and 4 MiB of UTF-8 output. Only completed responses qualify. Changes to the text, prompt, service, key or generation settings prevent stale matches.

**Usage Statistics** counts completed results reused locally, requests joined during generation and successful network requests separately. For example, if three notes share one generation, you’ll see two requests joined and one successful network request when it finishes. The server hit rate is the share of input tokens served from the provider's cache across requests with reported cache data. Missing usage is shown as a dash. Timing averages cover successful network requests, including time to first visible text. Big Bang saves aggregate counts and timing totals on this Mac across restarts and upgrades. **Clear Local Cache and Reset Stats** clears those totals and cached results while leaving open notes intact.

Big Bang requests [streaming usage](https://developers.openai.com/api/reference/resources/chat/subresources/completions/methods/create/) automatically for OpenAI Chat Completions. For other Chat Completions services with streaming enabled, turn on **Request Streaming Usage** only if the service supports `stream_options.include_usage`. Leave it off if the service already reports usage. If the provider rejects that option, turn it off and retry.

**Optimize Long Text Caching (Experimental)** works with both Responses and Chat Completions, including custom endpoints. It is off by default. Enable it if you often translate, explain and summarize the same long document. At 4,096 UTF-8 bytes or more, these built-in tasks can share a common instruction block and original text, with the task selector at the end. This adds instructions and may change results. Short inputs, modified prompts, custom presets and Assistant keep the usual request format. For matching requests to the official OpenAI API, Big Bang also sets `prompt_cache_key` using only the shared instruction version and app language. Server-side savings depend on the provider and model. See [OpenAI prompt caching](https://developers.openai.com/api/docs/guides/prompt-caching/) and [DeepSeek context caching](https://api-docs.deepseek.com/guides/kv_cache/).

### Settings and appearance

Settings groups General, Model Service, Presets and Text Reading. Choose **简体中文** or **English** to update the interface immediately. Launch at Login reflects the system's actual state and offers a link to Login Items when approval is needed. Login launches stay in the menu bar.

Scroll through **Presets** with the pointer over any unfocused prompt. To scroll inside a long prompt, click it and start scrolling there. At the top or bottom, keep scrolling to move the page. Short prompts always scroll the page.

You can delete the last preset or choose **Clear All** and confirm. An empty list stays empty after relaunch and releases all preset shortcuts. Undo the clear before adding or restoring presets or quitting the app. **Restore Defaults** adds missing built-ins without replacing existing edits.

Deleting a preset shows **Undo Delete**, which restores the most recently deleted preset's content, shortcut and position. The notice stays until dismissed, undone or replaced by another deletion; it is not retained after quitting the app. New presets receive an available Control–Option number shortcut, adding Shift when needed. If all automatic combinations are in use, the app keeps the current list and asks you to free a shortcut.

Notes use native Liquid Glass on macOS 26 and later, with a system material fallback on older versions or with Reduce Transparency enabled. Preview Note is an offline UI demonstration.

## Privacy

Selected text and prompts are sent to the configured model service. API keys are stored in Keychain; notes remain in memory. Bundled rendering works offline, but remote images and opened links can access external services. See [Privacy](docs/privacy.md).

## Development

Use `./scripts/app.py build`, `run`, `test`, `package` and `release --dry-run`. Open `BigBang.xcodeproj` for native Xcode development. Product checks and Markdown tooling are described in [Development](docs/development.md).

## Contributing

See [Contributing](CONTRIBUTING.md). Maintained by [Mayflies](https://github.com/mayflies-app); optional support is available through [GitHub Sponsors](https://github.com/sponsors/nshcr).

## License

[MIT](LICENSE).
