# Using Big Bang

**English** · [简体中文](usage.zh-Hans.md)

[Install](../README.md#install) · [Presets](#choose-a-preset) · [Notes](#compare-and-edit-results) · [Follow-ups](#ask-a-follow-up) · [Caching](#reuse-results) · [Recovery](#recover-settings)

## Connect a model service

In **Settings → Model Service**, enter the provider’s base URL, including any path prefix. Big Bang appends the route for your API type.

| Service | API Base URL | API Type | Model Name |
| --- | --- | --- | --- |
| OpenAI defaults | `https://api.openai.com/v1` | Responses | `gpt-4.1-mini` |
| Example local server | `http://127.0.0.1:11434/v1` | Chat Completions | A model installed on the server |

Use HTTPS for remote services. Omit `/responses` or `/chat/completions`, credentials, query parameters and fragments. If a redirect fails, enter the final base URL.

OpenAI requires an API key. **Leaving the field blank keeps any saved key**. Before switching to a service that needs no key, click the trash icon beside the field and confirm deletion.

**Test Connection** sends a fixed message with the global model and any saved key. Your provider may charge for it. The test bypasses result caching and usage statistics.

### If a request fails

Check the model ID and API type first. Then open **Generation and Cache Options**.

- Turn off **Stream Output** if the service returns one JSON response.
- Set **Reasoning Effort** to **Service Default** unless your model supports a specific level. Higher effort can take longer and cost more.
- For custom Chat Completions services, set **Thinking** only if the service supports `thinking.type`. **Off** also omits the effort parameter.

## Choose a preset

Choose **Search Presets…** from the menu bar, type part of a name, then use the arrow keys and Return. In **Settings → General**, you can assign a search shortcut, enable **Launch at Login** or switch languages. Language changes update the default prompts immediately and preserve your edits.

Explain and Summarize use the interface language. Translate targets that language unless most of the input is already in it, in which case it switches to the other language (English or Simplified Chinese).

In **Settings → Presets**, edit instructions, record a shortcut or choose a model on the same service. Leave the model blank to inherit the global setting. **Custom Reasoning** overrides reasoning options for that preset. **Restore Defaults** adds missing built-ins and keeps your edits.

### Review text before sending

Enable **Direct Input** for a blank editor, as Assistant does by default. Return adds a line and ⌘Enter submits. The limit is 100 KB of UTF-8 text.

When using a selection shortcut, release the keys and stay in the source app. If direct reading fails, Big Bang can [copy the text with ⌘C](privacy.md#reading-selected-text) when **Settings → Text Reading → Read via Clipboard** is on. Avoid copying anything else until it finishes. Check the draft, as some editors copy a whole line when nothing is selected.

If the editor opens empty, type or paste the text. If focus changes during capture, select the text again and rerun the preset. After a change to the service, key, model or instructions, check the destination and text in the draft.

## Compare and edit results

Expand **Source** to see your original input. Big Bang cleans up stray whitespace, invisible copy artifacts and terminal formatting for the model. Use fenced code blocks to preserve indentation and blank lines.

| Task | Action |
| --- | --- |
| Compare presets | Choose another preset in the title. It uses the original input and stops any unfinished answer. With caching on, completed answers stay in tabs. |
| Process the answer | In **More**, choose **Process Full Result (Markdown)** or select a passage and choose **Review Selection in Draft**. |
| Read while text arrives | Scroll up or select text to pause automatic scrolling. **Jump to Latest** resumes it. |
| Get a fresh answer | **Retry** sends the input again with the latest available preset settings. If you stop it or it fails, use **Restore Previous Result** when caching is on. |
| Correct the input | **Edit Input** stops generation. **Back to Result** discards edits. Submitting replaces the answer, clears old tabs and uses the edit for future retries. |

You can open up to eight notes. **Pin** keeps a note in view. Use **Copy Full Result (Markdown)** in the title bar to save the entire answer before closing with ⌘W. To copy a passage, select it and choose **Copy** from the context menu.

## Ask a follow-up

1. On a completed answer, click **Follow-up**. Include the source, result, both or a selected passage.
2. Check the destination and type your question. Follow-ups use the global model even if the original preset uses another model.
3. Press ⌘Enter or choose **Ask in New Note**. To continue the branch, ask again without selecting text. Expand **View context** to check which earlier turns will be sent.

To branch from an earlier turn, click the turn number and choose **Ask from here**. Only the initial material and turns through that point accompany your question. **Edit Question** keeps the preceding context.

If the question and encoded context exceed 100 KB, shorten the question or start fresh with **Initial material only**, **Current answer only** or a selected passage.

## Reuse results

In **Settings → Model Service → Generation and Cache Options**, choose a **Local Result Cache** mode.

| Mode | What happens on a repeat request |
| --- | --- |
| This Note Only (default) | Reuse a matching answer within the open note. |
| All Notes | Reuse across notes or join an identical request in progress. Stopping one note leaves other readers connected. |
| Off | Send each request again. Switching to Off immediately removes inactive tabs. |

A **Cached** answer needs no network request. Matching depends on the cleaned input, instructions, service, key and effective generation settings. The request cache holds up to 32 answers totaling at most 4 MiB for up to 10 minutes.

Tabs can outlast the request cache. Each note keeps up to seven previous results totaling at most 4 MiB, including any answer saved during a retry. Remove an old result in **More** to make room.

### Provider caching and usage

**Optimize Prompt Caching** lets the provider reuse a common prefix for the default Translate, Explain and Summarize instructions on the same text. It is off by default. The threshold is 4,096 UTF-8 bytes after cleanup. **Include short text** adds instructions even to small requests and can increase costs.

**Usage Statistics** distinguishes local hits, joined requests and successful API requests. The server cache hit rate counts only input tokens with cache data. A dash means no usable data. For custom streaming Chat Completions services, enable **Request Streaming Usage** only if usage is missing and the service supports `stream_options.include_usage`.

## Recover settings

If Big Bang pauses requests and shortcuts, choose **Recover Settings…** from the menu bar. Enter only a base URL you trust with the existing Keychain key.

- **Missing settings** — If a key may remain, confirm the destination with **Use This Address**.
- **Unreadable settings** — If a newer version wrote them, try that version first. To reset presets and options, choose **Back Up and Reset…** and save to a new file. Big Bang verifies the backup before resetting. Keep it private because it can contain prompts and service addresses.

Cancel to leave the current settings untouched. Recovery keeps the saved key. See [removing local data](privacy.md#removing-data).
