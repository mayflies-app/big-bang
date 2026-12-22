# Privacy

## Local Data

API keys use the macOS Keychain service `app.mayfiles.BigBang.openai`. Model settings, endpoints, interface choices and presets use macOS user defaults. Closing a note removes its private in-memory results. If you choose **All Notes** in Model Service settings, completed outputs can remain in memory for reuse for up to 10 minutes after generation, even after you close the note. Outputs can contain parts of the original input. The cache stores request digests and outputs. It does not save raw inputs or credentials as cache keys.

With **All Notes**, notes making identical requests can share one model response. A note that joins while generation is in progress receives the text already generated. Stopping or closing one note ends its participation. Big Bang cancels the network request when the last participating note stops or closes. **Retry** always starts a new request.

Quitting clears the in-memory result cache. Big Bang saves aggregate request, cache and token counts and timing totals in macOS user defaults across launches. These statistics contain no text, prompts, responses, request digests or API keys. **Clear Local Cache and Reset Stats** removes cached outputs and saved totals without changing visible notes. Provider-side caching is independent of these controls.

Keys are not written to settings, command lines or logs. Changing another setting does not rewrite the key. The app does not display raw error response bodies.

### Removing Data

Delete a saved key through Settings before uninstalling if you want to remove that Keychain item. Quit the app before removing its bundle or preferences. Removing the app does not revoke a service-side API key; revoke it with the provider if needed.

## Network Access

The app sends selected text, preset prompts and the configured key to the selected HTTP(S) endpoint. Responses requests set `store=false`; the service's own retention policy still applies. An unauthenticated service receives no Authorization header after the saved key is deleted.

Markdown parsers, fonts, syntax highlighting, math and diagram rendering are bundled locally. HTTP(S) images can contact their source; opening an external link uses the system app. Local-file and SVG images are blocked, raw HTML is shown as text and fenced code is not executed. WebKit uses a nonpersistent data store.

## Permissions

Accessibility permission lets Big Bang read the focused control's selection on a shortcut. It checks the field before requesting the selection, rejects recognized password fields and stops if it cannot establish focus or the security check times out. Big Bang also skips a selection shortcut when the focused control reports that an input method is still composing text.

During capture, Big Bang watches for changes to the active application, focused window, control and selection. Support varies by app. It rechecks the source after credential lookup and before automatic processing. Closing the note or taking over input ends observation. There is no ongoing selection monitoring between shortcuts.

If **Read via Clipboard** is enabled and direct reading fails, Big Bang waits for the shortcut to be released, saves the available clipboard items and formats in memory, and sends ⌘C to the source application. If it cannot save every format, it skips copying. Clipboard results require explicit submission before Big Bang contacts a model.

Big Bang tries to restore the original items and formats in order. Its temporary marker and the restored contents stay on this Mac. To share the restored contents through Universal Clipboard, copy them again. The source app controls sharing for its own ⌘C operation.

Big Bang leaves detected conflicting writes alone. The clipboard change count cannot identify the writer, so an unrelated write can still look like the expected copy and be replaced during restoration. Keep the source app focused and avoid other clipboard operations until capture finishes. Disable **Read via Clipboard** to avoid this temporary clipboard access.

Launch at Login uses macOS Login Items and can require system approval. System permission dialogs follow the macOS language independently of the app language.
