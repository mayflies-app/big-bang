# Privacy

**English** · [简体中文](privacy.zh-Hans.md)

A preset can send selected text to your model service immediately. To review it first, enable **Direct Input** in **Settings → Presets** and paste the text yourself. **Preview Note** runs entirely on your Mac.

## Reading selected text

Big Bang uses Accessibility to read the selection in the focused control. Opening preset search checks focus without reading the selection. Big Bang watches for changes only during capture. It rejects recognized password fields and stops if it cannot verify focus or detects an input method still composing text.

**Read via Clipboard** is on by default in **Settings → Text Reading**. If direct reading fails, Big Bang can save the clipboard in memory and send ⌘C to the source app. It skips the copy if it cannot save every format. Copied text always requires your confirmation.

Big Bang tries to restore all items and formats in order. It leaves detected conflicts alone, but the clipboard change count cannot identify the writer. Another copy during capture could be overwritten. Turn off this option to avoid temporary clipboard access.

Restored items stay on this Mac. Copy them again to share via Universal Clipboard. The source app controls sharing of its own ⌘C operation.

## What leaves your Mac

Model requests include the model settings and any saved API key. The configured service also receives the following content.

| Action | Content sent |
| --- | --- |
| Run a preset | Preset instructions and chosen input. Whitespace cleanup does not redact sensitive text. |
| Process a result | The full answer as Markdown or the passage you confirm in **Review Selection in Draft**. |
| Ask a follow-up | Attached material and your question go to the global model. Continuing a branch adds the questions and answers through the chosen turn. Check **View context** before continuing. |
| Test Connection | A fixed message using the global model. No selection or preset is included. |

HTTP sends requests without transport encryption. Redirects must preserve POST, protocol, host and port. Big Bang sets `store: false` for Responses requests. The provider’s retention and caching policies still apply.

With **Optimize Prompt Caching** enabled, a request can include all three built-in document instructions, but never your edits to other presets. Eligible OpenAI requests can include a fixed routing label and cache breakpoints. Big Bang sends no extra requests to warm the cache.

### Images and links

Markdown, fonts, math and diagrams render locally in a nonpersistent WebKit session. Code blocks do not execute. Remote images are blocked by default. **More → Allow Remote Images in This Note** lets image hosts receive requests, including when you revisit a result. External links open in the system app.

## What stays on your Mac

| Data | Storage and lifetime |
| --- | --- |
| API key | macOS Keychain under `app.mayfiles.BigBang.openai`. Big Bang keeps it out of preferences and logs. |
| Presets and preferences | macOS user defaults. A [settings backup](usage.md#recover-settings) can contain your prompts and service address. The key stays in Keychain. |
| Notes and conversations | In memory. Closing a note removes its tabs. Open follow-up notes retain their branch history. Big Bang saves no conversation archive. |
| Request cache | In-memory request digests and answers, which may quote your input. In [All Notes mode](usage.md#reuse-results), answers can be reused for up to 10 minutes after generation, even after closing the note. |
| Usage statistics | Aggregate counts and timings persist in user defaults. They contain no prompts, answers, request digests or keys. Session counters clear on quit. |

## Removing data

- **Clear Cache and Reset All Stats** removes cached answers and both sets of counters. Open tabs and conversation history remain until you close the notes. Quit to clear all in-memory notes and results.
- In **Settings → Model Service**, click **Delete saved API key** to remove the local key. To revoke it, use your provider’s controls.
- Delete settings backups separately. Quit before removing the app or its preferences. If a key may remain after preferences are removed, Big Bang pauses requests and shortcuts until you confirm a trusted service address.
