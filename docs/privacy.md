# Privacy

## Local Data

API keys use the macOS Keychain service `app.mayfiles.BigBang.openai`. Model settings, endpoints, interface choices and presets use macOS user defaults. A note holds its original input, current output and, when caching is enabled, up to seven previous result tabs (4 MiB total for previous outputs). Tabs are in memory only and can outlive a cache entry. While retrying, the last complete answer counts toward the same limit. You can restore it if you stop the retry or the request fails. A successful retry replaces it. Closing a note removes its private results. Turning caching off removes inactive tabs. Clearing the request cache leaves open tabs intact. If you choose **All Notes** in Model Service settings, completed outputs can remain in memory for reuse for up to 10 minutes after generation, even after you close the note. Outputs can contain parts of the original input. The cache stores request digests and outputs. It does not save raw inputs or credentials as cache keys.

Each follow-up note keeps the selected material and the questions and answers on its own path in memory. Closing a parent leaves that context available to its descendants. Closing a leaf removes it from the branch outline. Big Bang does not save a separate conversation archive. Turning off result caching or clearing the cache leaves the context of open notes intact.

With **All Notes**, notes making identical requests can share one model response. A note that joins while generation is in progress receives the text already generated. Stopping or closing one note ends its participation. Big Bang cancels the network request when the last participating note stops or closes. **Retry** always starts a new request.

Quitting clears the in-memory result cache and the **This Session** counters. Big Bang saves aggregate request, cache and token counts and timing totals in macOS user defaults across launches. These statistics contain no text, prompts, responses, request digests or API keys. **Clear Cache and Reset All Stats** removes cached outputs and both sets of counters without changing visible notes. Provider-side caching is independent of these controls.

Keys are not written to settings, command lines or logs. Changing another setting does not rewrite the key. Closing Settings clears a successfully saved key from its input field. A failed replacement stays in memory so you can correct it. The editor uses an in-memory digest to recognize the key it saved. The app does not display raw error response bodies.

When there are no saved settings, Big Bang checks whether a Keychain entry may remain. In that case it pauses requests and shortcuts until you confirm a service address. This check requests item metadata only.

If the settings cannot be read, Big Bang pauses requests and shortcuts. **Recover Settings…** saves the original settings value in a property list at a location you choose before resetting it. The backup can contain private prompts, model names and service addresses. Keep it private. The recovery process does not export or replace the Keychain item. Enter only a service address you trust with that key.

### Removing Data

Choose **Delete saved API key** in Settings and confirm to remove the local Keychain item. Delete any settings backup you saved separately if you no longer need it. Quit the app before removing its bundle or preferences. Removing the app does not revoke a service-side API key; revoke it with the provider if needed.

## Network Access

The app sends the chosen input, preset instructions and any configured key to the selected HTTP(S) endpoint. Before sending, it cleans up whitespace and common copy artifacts in the chosen text and questions. The original stays in the note. Cleanup does not redact sensitive information. A redirect can only forward a model request if it preserves the POST method, protocol, host and effective port. Responses requests set `store=false`. The service's own retention policy still applies. An unauthenticated service receives no Authorization header after the saved key is deleted.

**Optimize Prompt Caching** can send the three bundled document rules together and put the chosen task after the cleaned text. It never includes another preset’s custom instructions. Eligible long requests to the official OpenAI endpoint can include a fixed routing label and cache breakpoints after the chosen material or before new questions. These labels contain no document text, content digest, device identifier or credential. Big Bang requests no extended cache lifetime and sends no extra model calls to prepare the cache. The provider controls cache availability and retention.

Markdown parsers, fonts, syntax highlighting, math and diagram rendering are bundled locally. HTTP(S) images are blocked by default. Allowing them for a note permits requests to their sources, including when revisiting results. Turning images off cannot undo previous requests. External links open in the system app and may contact other services. Local-file and SVG images are blocked, raw HTML is shown as text and fenced code is not executed. WebKit uses a nonpersistent data store.

**Follow-up** uses the configured service and global model. The first question sends only the fields you select. Continuing a branch sends that initial material, all questions and answers through the chosen turn, and your new question. Other branches and later turns are excluded. Open **View context** to check the history before sending. Choosing **Current answer only** or a selected passage starts over with that material. Editing a question keeps its earlier context. If the service, model or key changes, review the destination before resending existing context.

**Test Connection** uses the global model, configured endpoint and saved key with a fixed test message. A full-result action uses the answer’s Markdown. If the destination has changed, processing that answer or its selected text opens a draft for review. This applies to shortcuts, search and the menu bar too. **More** always opens a draft for a selection, as do Direct Input and Assistant destinations. The new note holds its own input even after the original note closes.

## Permissions

Accessibility permission lets Big Bang read the focused control’s selection on a preset invocation. Opening preset search checks the external focused element without reading selected text. Choosing a selection preset checks that element again. It checks the field before requesting the selection, rejects recognized password fields and stops if it cannot establish focus or the security check times out. Big Bang also skips a selection shortcut when the focused control reports that an input method is still composing text.

During capture, Big Bang watches for changes to the active application, focused window, control and selection. Support varies by app. It rechecks the source after credential lookup and before automatic processing. Closing the note or taking over input ends observation. There is no ongoing selection monitoring between shortcuts.

If **Read via Clipboard** is enabled and direct reading fails, Big Bang waits for the shortcut to be released, saves the available clipboard items and formats in memory, and sends ⌘C to the source application. If it cannot save every format, it skips copying. Clipboard results require explicit submission before Big Bang contacts a model.

Big Bang tries to restore the original items and formats in order. Its temporary marker and the restored contents stay on this Mac. To share the restored contents through Universal Clipboard, copy them again. The source app controls sharing for its own ⌘C operation.

Big Bang leaves detected conflicting writes alone. The clipboard change count cannot identify the writer, so an unrelated write can still look like the expected copy and be replaced during restoration. Keep the source app focused and avoid other clipboard operations until capture finishes. Disable **Read via Clipboard** to avoid this temporary clipboard access.

Launch at Login uses macOS Login Items and can require system approval. System permission dialogs follow the macOS language independently of the app language.
