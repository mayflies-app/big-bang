import AppKit
import SwiftUI
import Carbon
import BigBangCore
import BigBangNetworking
import BigBangSelection
import CryptoKit

// Native fixtures run in a separate process, with in-memory preferences.
// Keep their launch paths separate from normal app and credential setup.
extension AppDelegate {
    func runVerification(_ mode: LaunchMode) {
        switch mode {
        case .input:
            let focusOnly = CommandLine.arguments.contains("--capture-focus-only")
            let fixture = argument("--fixture-app")
            let loopback = focusOnly ? nil : fixtureBaseURL
            guard focusOnly || (loopback != nil && fixture != nil) else {
                fputs("Manual input requires the loopback runner and external fixture. Use acceptance.py input.\n", stderr)
                NSApp.terminate(nil)
                return
            }
            runFixture { [self] url in
                store.configuration = Configuration(language: .simplifiedChinese)
                await StickyPresetSwitchVerification.runManualInput(reportURL: url, fixture: fixture, loopback: loopback, changeService: {
                    self.store.configuration.model = self.store.configuration.model == "fixture" ? "gpt-4.1-mini" : "fixture"
                }, clipboardPhase: self.clipboardPhase, openCapture: { preset, selection, key, start in
                    try await self.prepareTriggeredSticky(preset, context: self.triggerContext, selection: selection,
                                                          readKey: key, readAutomaticKey: { try key() }, start: start)
                })
            }
        case .markdown, .preview:
            runFixture { [self] in await StickyMarkdownVerification.run(reportURL: $0, registerPreview: track) }
        case .settings:
            runFixture { [self] in await SettingsInputVerification.run(reportURL: $0, verifyHotkeys: checkPresetKeyboardShortcuts) }
        case .streaming:
            runFixture(StickyStreamingLayoutVerification.run)
        case .layout:
            runFixture { [self] in await StickyPresetLayoutVerification.run(reportURL: $0, registerPreview: track) }
        case .presets:
            if CommandLine.arguments.contains("--reading-only") {
                runFixture { [self] url in
                    let search = searchPanel.verifySearch { panel in
                        self.snapshot(panel, name: "search.png", includeFrame: true)
                    }
                    await StickyPresetSwitchVerification.runReading(reportURL: url, search: search)
                }
                return
            }
            guard let fixtureBaseURL else { NSApp.terminate(nil); return }
            runFixture { [self] in await StickyPresetSwitchVerification.run(baseURL: fixtureBaseURL, reportURL: $0, registerPreview: track) }
        case .preferences: runPreferencesTest()
        case .noteSelection: runStickySelectionTest()
        case .selection: runSelectionTest()
        case .integration: runIntegrationTest()
        case .application, .demo, .diagnostic: return
        }
    }

    private func argument(_ name: String) -> String? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: name), args.count > index + 1 else { return nil }
        return args[index + 1]
    }
    private var reportURL: URL? { argument("--report").map { URL(fileURLWithPath: $0) } }
    private var fixtureBaseURL: String? {
        guard let base = argument("--test-base-url"), let url = URL(string: base),
              url.host == "127.0.0.1", url.scheme == "http", url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        return url.absoluteString
    }
    private func runFixture(_ run: @escaping @MainActor (URL) async -> Void) {
        guard let reportURL else { NSApp.terminate(nil); return }
        Task { await run(reportURL) }
    }

    @MainActor private final class PreferencesLoginItemManager: LoginItemManaging {
        var status: LoginItemStatus = .disabled
        var fail = false
        var registrations = 0
        var removals = 0
        func register() throws {
            registrations += 1
            if fail { throw AppError.literal("fixture failure") }
            status = .enabled
        }
        func unregister() throws {
            removals += 1
            if fail { throw AppError.literal("fixture failure") }
            status = .disabled
        }
        func openSystemSettings() {}
    }
    private func runPreferencesTest() {
        // Real native controls and persistent settings, with isolated credentials,
        // login-item operations, and output. Never register a real login item.
        guard let reportURL else { NSApp.terminate(nil); return }
        let previouslyFrontmost = NSWorkspace.shared.frontmostApplication
        let environment = ProcessInfo.processInfo.environment
        let mode = environment["MACOS_LOCALIZATION_TEST_MODE"] ?? "normal"
        // Preserve the fresh absolute path reserved by the runner. Foundation may
        // alias an existing /private/tmp directory to /tmp after reservation.
        let outputURL = reportURL.deletingLastPathComponent()
        let suiteDigest = SHA256.hash(data: Data(outputURL.path.utf8)).map { String(format: "%02x", $0) }.joined()
        let managedSuite = environment["MACOS_LOCALIZATION_TEST_SUITE"]
        let suiteName = managedSuite ?? "app.mayfiles.BigBang.preferences-test.\(UUID().uuidString)"
        let expectedSuite = "app.mayfiles.BigBang.localization-test.\(suiteDigest)"
        let progressURL = outputURL.appendingPathComponent("localization-progress.json")
        let runtimeURL = outputURL.appendingPathComponent("fixture-data", isDirectory: true)
        func rejectControl(_ message: String) {
            let report: [String: Any] = ["passed": false, "error": message, "realLoginItemMutations": 0,
                "modelRequests": 0, "keychainOperations": 0]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: reportURL, options: .atomic)
            }
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
        guard ["normal", "fail", "hold"].contains(mode) else { rejectControl("Unknown localization fixture mode"); return }
        if let managedSuite {
            guard managedSuite == expectedSuite,
                environment["MACOS_LOCALIZATION_TEST_DIRECTORY"] == runtimeURL.path,
                environment["MACOS_LOCALIZATION_TEST_PROGRESS"] == progressURL.path else {
                rejectControl("Localization fixture ownership does not match the fresh output directory"); return
            }
        } else if mode != "normal" {
            rejectControl("Controlled localization checks require the common native test runner"); return
        }
        guard let defaults = UserDefaults(suiteName: suiteName) else { NSApp.terminate(nil); return }
        // Exercise the period switch with saved aggregate counts, without a request or a real user domain.
        let savedUsage = ["localHits": 6, "coalescedRequests": 4, "completedRequests": 42,
                          "inputTokens": 25_000, "measuredInput": 20_000, "cachedTokens": 5_000,
                          "outputTokens": 2_250, "firstText": 17_640, "firstTextCount": 42, "duration": 136_500]
        defaults.set(try? JSONEncoder().encode(savedUsage), forKey: "usageStatistics.v1")
        ModelCache.shared.enableStatisticsPersistence(in: defaults)
        let isolatedStore = SettingsStore(defaults: defaults)
        let firstLaunchLanguage = isolatedStore.configuration.language
        var recoveryChecks = ["firstLaunchNeedsNoRecovery": !isolatedStore.needsRecovery]
        var inspected = false
        let orphaned = SettingsStore(defaults: defaults, credentialMayExist: { inspected = true; return true })
        recoveryChecks["orphanKeyPausesRequests"] = inspected && orphaned.needsRecovery && !orphaned.needsBackup &&
            (try? orphaned.save(Configuration())) == nil && defaults.object(forKey: "configuration") == nil
        let target = "https://fixture.example/v1"
        recoveryChecks["orphanKeyRequiresValidEndpoint"] = (try? orphaned.recover(endpoint: "")) == nil &&
            orphaned.needsRecovery && defaults.object(forKey: "configuration") == nil
        let concurrent = SettingsStore(defaults: defaults, credentialMayExist: { true })
        do {
            try orphaned.recover(endpoint: target)
            inspected = false
            let restored = SettingsStore(defaults: defaults, credentialMayExist: { inspected = true; return true })
            recoveryChecks["orphanKeyUsesConfirmedEndpoint"] = !orphaned.needsRecovery && !restored.needsRecovery &&
                restored.configuration.apiBaseURL == target && !inspected
            recoveryChecks["orphanKeyPreservesConcurrentRepair"] =
                (try? concurrent.recover(endpoint: "https://other.example/v1")) == nil &&
                SettingsStore(defaults: defaults).configuration.apiBaseURL == target
        } catch { recoveryChecks["orphanKeyUsesConfirmedEndpoint"] = false }
        defaults.removeObject(forKey: "configuration")
        recoveryChecks["missingSavedEndpointRequiresRecovery"] = ["{}", #"{"apiBaseURL":null}"#].allSatisfy { json in
            let data = Data(json.utf8)
            defaults.set(data, forKey: "configuration")
            let incomplete = SettingsStore(defaults: defaults)
            return incomplete.needsRecovery && (try? incomplete.save(Configuration())) == nil &&
                defaults.data(forKey: "configuration") == data
        }
        let unreadable = Data("{invalid".utf8)
        defaults.set(unreadable, forKey: "configuration")
        let damagedStore = SettingsStore(defaults: defaults)
        recoveryChecks["invalidSettingsCannotBeOverwritten"] = damagedStore.needsRecovery && damagedStore.needsBackup &&
            (try? damagedStore.recover(endpoint: target)) == nil &&
            (try? damagedStore.save(Configuration())) == nil && defaults.data(forKey: "configuration") == unreadable
        let archive = outputURL.appendingPathComponent("settings-recovery.plist")
        let recoveredEndpoint = "https://gateway.example/v1"
        recoveryChecks["recoveryRequiresConfirmedEndpoint"] = (try? damagedStore.recover(endpoint: "", backup: archive)) == nil &&
            !FileManager.default.fileExists(atPath: archive.path)
        recoveryChecks["failedBackupKeepsOriginal"] = (try? damagedStore.recover(endpoint: recoveredEndpoint, backup: outputURL)) == nil &&
            damagedStore.needsRecovery && defaults.data(forKey: "configuration") == unreadable
        do {
            try damagedStore.recover(endpoint: recoveredEndpoint, backup: archive)
            let restored = SettingsStore(defaults: defaults)
            let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: archive), format: nil) as? [String: Data]
            recoveryChecks["recoveryPreservesArchiveAndDestination"] = plist?["configuration"] == unreadable &&
                !damagedStore.needsRecovery && !restored.needsRecovery && restored.configuration.apiBaseURL == recoveredEndpoint
        } catch { recoveryChecks["recoveryPreservesArchiveAndDestination"] = false }
        defaults.set("invalid-type", forKey: "configuration")
        let outdatedStore = SettingsStore(defaults: defaults)
        let externallyUpdated = try? JSONEncoder().encode(Configuration(language: .english))
        defaults.set(externallyUpdated, forKey: "configuration")
        recoveryChecks["recoveryPreservesConcurrentRepair"] = outdatedStore.needsRecovery &&
            (try? outdatedStore.recover(endpoint: recoveredEndpoint, backup: outputURL.appendingPathComponent("original-settings.plist"))) == nil &&
            defaults.data(forKey: "configuration") == externallyUpdated
        defaults.removeObject(forKey: "configuration")
        try? isolatedStore.save(Configuration(language: .simplifiedChinese))
        let manager = PreferencesLoginItemManager()
        let controller = LoginItemController(manager: manager)
        let preview = SettingsWindow()
        let editor = SettingsEditor(configuration: isolatedStore.configuration, save: { [weak self] configuration, key in
            guard key.isEmpty else { throw AppError.literal("fixture must not write credentials") }
            try isolatedStore.save(configuration)
            self?.refreshLocalization(configuration: configuration)
            preview.title = L10n.string(.settingsTitle)
        }, deleteKey: {})
        let note = createSticky(preset: Preset.defaults[2], source: "Local fixture")
        note.updateConfiguration(isolatedStore.configuration)
        note.model.output = "Existing output stays unchanged."
        note.model.state = .statusCompleted
        note.showWindow(nil)
        var demoCount = 0
        preview.contentView = GlassSurface.wrap(NSHostingView(rootView: SettingsView(editor: editor,
            demo: { demoCount += 1 }, onRecordingChange: { _ in }, initialSection: .general, loginItems: controller)), cornerRadius: 12)
        preview.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        func label(_ window: NSWindow, _ identifier: String) -> String? {
            guard let element = accessibilityElement(in: window, identifier: identifier) else { return nil }
            let selector = NSSelectorFromString("accessibilityLabel")
            guard element.object.responds(to: selector) else { return nil }
            return element.object.perform(selector)?.takeUnretainedValue() as? String
        }
        func snapshotCacheSettings(_ language: String) async {
            guard let view = preview.contentView, let scroll = scrollView(in: view),
                  let document = scroll.documentView else { return }
            let clip = scroll.contentView
            let origin = clip.bounds.origin
            let bottom = document.isFlipped ? document.bounds.maxY - clip.bounds.height : document.bounds.minY
            clip.scroll(to: NSPoint(x: origin.x, y: bottom))
            scroll.reflectScrolledClipView(clip)
            try? await Task.sleep(for: .milliseconds(180))
            snapshot(preview, name: "settings-cache-\(language).png", includeFrame: true)
            clip.scroll(to: origin)
            scroll.reflectScrolledClipView(clip)
        }
        func staticText(_ identifier: String = "app.version") -> String? {
            guard let element = accessibilityElement(in: preview, identifier: identifier) else { return nil }
            for attribute in ["accessibilityValue", "accessibilityValueDescription", "accessibilityLabel"] {
                let selector = NSSelectorFromString(attribute)
                if element.object.responds(to: selector),
                   let value = element.object.perform(selector)?.takeUnretainedValue() as? String, !value.isEmpty {
                    return value
                }
            }
            return nil
        }
        func press(_ identifier: String) -> Bool {
            accessibilityElement(in: preview, identifier: identifier)?.accessibilityPerformPress() == true
        }
        func chooseStatisticsPeriod(_ index: Int) {
            let children = NSSelectorFromString("accessibilityChildren")
            guard let group = accessibilityElement(in: preview, identifier: "settings.cache.period")?.object,
                  group.responds(to: children),
                  let segments = group.perform(children)?.takeUnretainedValue() as? [NSObject],
                  segments.indices.contains(index) else { return }
            // NSAccessibilitySegment can return false after switching. Check the displayed counters.
            _ = NativeAccessibleElement(object: segments[index]).accessibilityPerformPress()
        }
        func finish(_ checks: [String: Bool], error: String? = nil, realStatus: String? = nil) {
            var report: [String: Any] = checks
            report["passed"] = error == nil && !checks.isEmpty && checks.values.allSatisfy { $0 }
            report["macOS"] = ProcessInfo.processInfo.operatingSystemVersionString
            report["realLoginItemStatusReadOnly"] = realStatus
            report["realLoginItemMutations"] = 0
            report["modelRequests"] = 0
            report["keychainOperations"] = 0
            report["fixtureSuite"] = suiteName
            report["fixtureMode"] = mode
            report["error"] = error
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: reportURL, options: .atomic)
            }
            preview.close(); closeAll()
            defaults.removePersistentDomain(forName: suiteName)
            _ = defaults.synchronize()
            previouslyFrontmost?.activate(options: [])
            if let error { fputs("FAIL: \(error)\n", stderr); exit(1) }
            NSApp.terminate(nil)
        }
        Task { @MainActor in
            var checks: [String: Bool] = [:]
            checks["firstLaunchMatchesSystemLanguage"] = firstLaunchLanguage == AppLanguage.preferred(in: Locale.preferredLanguages)
            checks.merge(recoveryChecks) { $0 && $1 }
            checks["chineseApplicationTitleRendered"] = preview.title == "大爆炸设置" && note.window?.title == "大爆炸 · 📝 总结"
            var renamed = Preset.defaults[0]
            renamed.name = "🌐 Translate"
            let renamedNote = StickyModel(preset: renamed, source: "Fixture")
            renamedNote.language = .simplifiedChinese
            renamedNote.updatePresets([renamed])
            checks["notePreservesNameMatchingAnotherLanguage"] = renamedNote.displayedPresetName == renamed.name
            let loginEvent = NSAppleEventDescriptor.appleEvent(withEventClass: AEEventClass(kCoreEventClass),
                eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            loginEvent.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
            checks["loginLaunchEventIsRecognized"] = Self.isLoginLaunch(loginEvent)
            checks["manualLaunchIsNotLoginLaunch"] = !Self.isLoginLaunch(nil) &&
                !Self.isLoginLaunch(NSAppleEventDescriptor.appleEvent(withEventClass: AEEventClass(kCoreEventClass),
                    eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)))
            checks["generalPageExposesNativeControls"] = await waitFor {
                accessibilityElement(in: preview, identifier: "settings.launchAtLogin") != nil &&
                    accessibilityElement(in: preview, identifier: "settings.language.en") != nil
            }
            let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let versionValue = build.isEmpty ? version : "\(version) (\(build))"
            checks["chineseSettingsVersionMatchesBundle"] = !version.isEmpty &&
                staticText() == "版本 \(versionValue)"
            print("DIAGNOSTIC: settings-version language=zh-Hans expected=版本 \(versionValue) observed=\(staticText() ?? "<missing>")")
            snapshot(preview, name: "settings-general-zh.png", includeFrame: true)
            checks["settingsTitlebar"] = preview.titleVisibility == .hidden && titlebarHasSurface(preview) &&
                sidebarDividerIsContinuous(preview) && accessibilityElement(in: preview, identifier: "settings.appIcon")?.accessibilityFrame().height == 44
            checks["previewButtonResponds"] = press("settings.preview") && demoCount == 1
            if #available(macOS 26.0, *), !CommandLine.arguments.contains("--standard-appearance"),
               !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                checks["nativeGlassSurface"] = note.window?.contentView is NSGlassEffectView && preview.contentView is NSGlassEffectView
            } else {
                checks["nativeMaterialFallback"] = note.window?.contentView is NSVisualEffectView && preview.contentView is NSVisualEffectView
            }
            checks["loginToggleRegistersThroughController"] = press("settings.launchAtLogin") && controller.status == .enabled && manager.registrations == 1
            checks["loginToggleUnregistersThroughController"] = press("settings.launchAtLogin") && controller.status == .disabled && manager.removals == 1
            checks["languageButtonSavesEnglishImmediately"] = press("settings.language.en") && isolatedStore.configuration.language == .english
            checks["englishGeneralLabelsRendered"] = await waitFor {
                label(preview, "settings.section.general") == "General" && label(preview, "settings.launchAtLogin") == "Launch at Login"
            }
            checks["englishSettingsVersionMatchesBundle"] = await waitFor {
                !version.isEmpty && staticText() == "Version \(versionValue)"
            }
            print("DIAGNOSTIC: settings-version language=en expected=Version \(versionValue) observed=\(staticText() ?? "<missing>")")
            checks["languagePersistsAcrossStoreReload"] = SettingsStore(defaults: defaults).configuration == isolatedStore.configuration
            checks["englishApplicationTitleAndNoStatusTooltip"] = preview.title == "Big Bang Settings" &&
                note.window?.title == "Big Bang · 📝 Summarize" &&
                statusItem.button != nil && statusItem.button?.toolTip == nil
            checks["englishStatusAccessibility"] = statusItem.button?.accessibilityLabel() == "Big Bang"
            checks["menuLanguageUpdatesImmediately"] = statusItem.menu?.items.contains(where: { $0.title == "Settings…" }) == true &&
                NSApp.mainMenu?.items.last?.title == "Edit"
            checks["existingNoteLanguageUpdatesWithoutChangingOutput"] = note.model.language == .english &&
                note.model.displayedPresetName == "📝 Summarize" && note.model.output == "Existing output stays unchanged."
            if let window = note.window {
                checks["noteAccessibilityIsEnglish"] = await waitFor { label(window, "sticky.copy") == "Copy Full Result (Markdown)" }
                snapshot(window, name: "sticky-en.png")
                checks["noteWindow"] = window.canBecomeKey && !window.isOpaque && window.level == .floating &&
                    window.collectionBehavior.contains(.canJoinAllSpaces) && note.hostingView.window === window
                checks["roundedCorners"] = cornersAreTransparent(window) && clipsRectangularHighlight(window)
                let buttons = ["sticky.copy", "sticky.arrow.clockwise", "sticky.pin", "sticky.xmark"]
                let frames = buttons.compactMap { accessibilityElement(in: window, identifier: $0)?.accessibilityFrame() }
                checks["alignedNoteActions"] = frames.count == buttons.count && frames.allSatisfy {
                    abs($0.height - 34) < 1 && abs($0.width - 34) < 1 && abs($0.midY - frames[0].midY) < 1
                }
                let pin = accessibilityElement(in: window, identifier: "sticky.pin")
                checks["unpinChangesWindowLevel"] = pin?.accessibilityPerformPress() == true && !note.model.pinned && window.level == .normal
                _ = await waitFor { label(window, "sticky.pin") == L10n.string(.notePin) }
                checks["repinChangesWindowLevel"] = accessibilityElement(in: window, identifier: "sticky.pin")?.accessibilityPerformPress() == true &&
                    note.model.pinned && window.level == .floating
            }
            snapshot(preview, name: "settings-general-en.png", includeFrame: true)
            if managedSuite != nil {
                let englishChecks = ["languageButtonSavesEnglishImmediately", "englishGeneralLabelsRendered",
                    "englishApplicationTitleAndNoStatusTooltip", "englishStatusAccessibility", "menuLanguageUpdatesImmediately",
                    "existingNoteLanguageUpdatesWithoutChangingOutput", "noteAccessibilityIsEnglish"]
                guard englishChecks.allSatisfy({ checks[$0] == true }) else {
                    finish(checks, error: "Native English localization checkpoint was not established"); return
                }
                do {
                    // The runtime snapshot is isolated fixture data; the recorder
                    // reclaims it after normal exit, failure, timeout or interruption.
                    try JSONEncoder().encode(isolatedStore.configuration).write(
                        to: runtimeURL.appendingPathComponent("configuration.json"), options: .atomic)
                    let progress: [String: Any] = ["stage": "english-visible", "language": "en",
                        "pid": Int(getpid()), "mode": mode, "settingsTitle": preview.title,
                        "fixtureSuite": suiteName]
                    try JSONSerialization.data(withJSONObject: progress, options: [.prettyPrinted, .sortedKeys])
                        .write(to: progressURL, options: .atomic)
                } catch {
                    finish(checks, error: "Could not write the owned localization checkpoint: \(error.localizedDescription)"); return
                }
                if mode == "fail" {
                    finish(checks, error: "Controlled failure after native English localization"); return
                }
                while mode == "hold" { try? await Task.sleep(for: .seconds(60)) }
            }
            preview.appearance = NSAppearance(named: .darkAqua)
            try? await Task.sleep(for: .milliseconds(150))
            snapshot(preview, name: "settings-general-en-dark.png", includeFrame: true)
            checks["darkTitlebar"] = titlebarHasSurface(preview) && sidebarDividerIsContinuous(preview)
            preview.appearance = NSAppearance(named: .aqua)
            manager.status = .requiresApproval; controller.refresh()
            checks["systemApprovalStateVisible"] = await waitFor {
                controller.isEnabled && accessibilityElement(in: preview, identifier: "settings.launchAtLogin.openSettings") != nil
            }
            manager.fail = true
            checks["failedSystemWriteKeepsRealState"] = press("settings.launchAtLogin") && controller.status == .requiresApproval &&
                controller.errorKey.map { L10n.string($0, language: .english) } == "Could not change launch at login. Check Login Items in System Settings, then try again."
            checks["systemWriteErrorRenderedInEnglish"] = await waitFor {
                accessibilityElement(in: preview, identifier: "settings.launchAtLogin.error") != nil
            }
            snapshot(preview, name: "settings-login-approval-en.png", includeFrame: true)
            manager.fail = false
            _ = press("settings.launchAtLogin")
            manager.status = .unavailable; controller.refresh()
            checks["unavailableStatusKeepsToggleOff"] = !controller.canToggle && !controller.isEnabled &&
                controller.errorKey.map { L10n.string($0, language: .english) }?.hasPrefix("Launch at login is unavailable.") == true
            manager.status = .disabled; controller.refresh()
            checks["presetsNavigationWorksInEnglish"] = press("settings.section.presets")
            checks["englishPresetsRendered"] = await waitFor {
                label(preview, "settings.preset.\(Preset.defaults[0].id).name") == "Preset Name" &&
                    isolatedStore.configuration.presets[0].name == "🌐 Translate"
            }
            checks["fourDefaultPresets"] = isolatedStore.configuration.presets.map(\.builtIn) ==
                [.translate, .explain, .summarize, .assistant]
            checks["englishAssistantPresetAvailable"] = await waitFor {
                label(preview, "settings.preset.\(Preset.defaults[3].id).name") == "Preset Name" &&
                    isolatedStore.configuration.presets[3].name == "🤖 Assistant" &&
                    statusItem.menu?.items.contains(where: { $0.title == "🤖 Assistant    ⌃⌥`" }) == true &&
                    note.model.availablePresets.contains(where: { $0.id == Preset.defaults[3].id && $0.name == "🤖 Assistant" })
            }
            let translationDirectInput = "settings.preset.\(Preset.defaults[0].id).directInput"
            let assistantDirectInput = "settings.preset.\(Preset.defaults[3].id).directInput"
            checks["englishDirectInputSwitchesRendered"] = await waitFor {
                label(preview, translationDirectInput) == "Direct Input for 🌐 Translate" &&
                    label(preview, assistantDirectInput) == "Direct Input for 🤖 Assistant"
            }
            checks["nativeDirectInputDefaults"] = !isolatedStore.configuration.presets[0].directInput &&
                isolatedStore.configuration.presets[3].directInput
            _ = press(translationDirectInput)
            checks["nativeDirectInputSwitchSavesOnlySelectedPreset"] = await waitFor {
                isolatedStore.configuration.presets[0].directInput && isolatedStore.configuration.presets[3].directInput
            }
            let translationPrefix = "settings.preset.\(Preset.defaults[0].id)"
            let originalOrder = isolatedStore.configuration.presets.map(\.id)
            let rows = ["settings.preset.add", "settings.preset.restore", translationPrefix + ".moveUp", translationPrefix + ".moveDown"]
            checks["presetActionTargets"] = rows.allSatisfy {
                (accessibilityElement(in: preview, identifier: $0)?.accessibilityFrame().height ?? 0) >= 34
            }
            _ = press(translationPrefix + ".moveUp")
            checks["presetBoundary"] = isolatedStore.configuration.presets.map(\.id) == originalOrder
            var reordered = originalOrder
            reordered.swapAt(0, 1)
            checks["movePresetDown"] = press(translationPrefix + ".moveDown") &&
                isolatedStore.configuration.presets.map(\.id) == reordered
            await Task.yield()
            checks["movePresetBackByID"] = press(translationPrefix + ".moveUp") &&
                isolatedStore.configuration.presets.map(\.id) == originalOrder
            await Task.yield()
            let overrideID = translationPrefix + ".customReasoning"
            checks["presetModelOverrideAvailable"] = label(preview, translationPrefix + ".model") == "Model for 🌐 Translate"
            let effortID = translationPrefix + ".reasoningEffort"
            checks["presetReasoningDefaultsToGlobal"] = isolatedStore.configuration.presets.allSatisfy { !$0.customReasoning } &&
                accessibilityElement(in: preview, identifier: effortID) == nil &&
                label(preview, overrideID) == "Custom Reasoning for 🌐 Translate"
            await Task.yield()
            checks["presetReasoningPressed"] = press(overrideID)
            checks["presetReasoningEnabled"] = isolatedStore.configuration.presets[0].customReasoning
            checks["presetReasoningTogglePersists"] = await waitFor {
                isolatedStore.configuration.presets.filter(\.customReasoning).map(\.id) == [Preset.defaults[0].id] &&
                    accessibilityElement(in: preview, identifier: effortID) != nil
            }
            editor.draft.presets[0].reasoning.effort = .none
            checks["presetReasoningIndependentOfGlobal"] = isolatedStore.configuration.presets[0].reasoning.effort == .none &&
                isolatedStore.configuration.reasoningEffort == .automatic
            snapshot(preview, name: "settings-presets-en.png", includeFrame: true)
            checks["presetReasoningPressedAgain"] = press(overrideID)
            checks["presetReasoningFollowsGlobalAgain"] = await waitFor {
                !isolatedStore.configuration.presets[0].customReasoning &&
                    accessibilityElement(in: preview, identifier: effortID) == nil
            }
            let previousCount = editor.draft.presets.count
            _ = press("settings.preset.add")
            checks["englishNewPresetHasEnglishInstructions"] = await waitFor {
                editor.draft.presets.count == previousCount + 1 && editor.draft.presets.last?.name == "New Preset" &&
                    editor.draft.presets.last?.prompt == "Process the text provided by the user."
            }
            editor.draft.presets[editor.draft.presets.count - 1].name = "My Custom Action"
            editor.draft.presets[editor.draft.presets.count - 1].shortcut = .init(keyCode: 40, modifiers: 6144, label: "⌃⌥K")
            editor.flush()
            let custom = editor.draft.presets.last!
            checks["statusMenuReflectsSavedCustomNameAndShortcutWithoutTooltip"] =
                statusItem.menu?.items.contains(where: { $0.title == "My Custom Action    ⌃⌥K" }) == true &&
                statusItem.menu?.items.contains(where: { $0.title == "My Custom Action    ⌃⌥4" }) == false &&
                statusItem.button != nil && statusItem.button?.toolTip == nil
            _ = press("settings.section.connection")
            checks["englishConnectionLabelsRendered"] = await waitFor { label(preview, "settings.endpoint") == "API Base URL" }
            checks["advancedOptionsCollapsed"] = accessibilityElement(in: preview, identifier: "settings.streaming") == nil
            checks["advancedOptionsOpened"] = press("settings.advanced")
            checks["cacheControlsAvailable"] = await waitFor {
                accessibilityElement(in: preview, identifier: "settings.resultCache") != nil &&
                accessibilityElement(in: preview, identifier: "settings.cache.hitRate") != nil &&
                accessibilityElement(in: preview, identifier: "settings.cache.measuredInput") != nil &&
                accessibilityElement(in: preview, identifier: "settings.cache.period") != nil &&
                accessibilityElement(in: preview, identifier: "settings.includeShortText") == nil &&
                accessibilityElement(in: preview, identifier: "settings.cache.coalescedRequests") != nil &&
                accessibilityElement(in: preview, identifier: "settings.sharedDocumentPrefix") != nil &&
                accessibilityElement(in: preview, identifier: "settings.includeStreamUsage") == nil &&
                isolatedStore.configuration.apiMode == .responses &&
                isolatedStore.configuration.resultCache == .note
            }
            for scope in [ResultCacheMode.off, .shared, .note] {
                editor.draft.resultCache = scope
                let expected = L10n.string(scope == .off ? .cacheOffDetail : scope == .shared ? .cacheSharedDetail : .cacheNoteDetail, language: .english)
                checks["cacheScopeDetail." + scope.rawValue] = await waitFor {
                    staticText("settings.cache.scopeDetail") == expected && !expected.hasPrefix("cache.")
                }
            }
            checks["responsesPrefixOptIn"] = !isolatedStore.configuration.sharedDocumentPrefix &&
                press("settings.sharedDocumentPrefix") && isolatedStore.configuration.sharedDocumentPrefix
            checks["shortTextInitiallyOff"] = await waitFor {
                accessibilityElement(in: preview, identifier: "settings.includeShortText") != nil &&
                    !isolatedStore.configuration.includeShortText
            }
            checks["shortTextOptIn"] = press("settings.includeShortText") && isolatedStore.configuration.includeShortText
            checks["englishStreamingLabel"] = label(preview, "settings.streaming") == "Stream Output"
            checks["englishGenerationOptions"] = await waitFor {
                accessibilityElement(in: preview, identifier: "settings.reasoningEffort") != nil &&
                    accessibilityElement(in: preview, identifier: "settings.thinking") == nil
            }
            snapshot(preview, name: "settings-connection-en.png", includeFrame: true)
            checks["connectionActionTargets"] = ["settings.preview", "settings.api.responses", "settings.api.chatCompletions"].allSatisfy {
                (accessibilityElement(in: preview, identifier: $0)?.accessibilityFrame().height ?? 0) >= 34
            }
            preview.appearance = NSAppearance(named: .darkAqua)
            checks["darkConnectionFields"] = await waitFor {
                darkFieldHasSurface(preview, identifier: "settings.endpoint") && darkFieldHasSurface(preview, identifier: "settings.key")
            }
            snapshot(preview, name: "settings-connection-en-dark.png", includeFrame: true)
            preview.appearance = NSAppearance(named: .aqua)
            await snapshotCacheSettings("en")
            let rate = "settings.cache.hitRate"
            let expectedRate = 0.25.formatted(.percent.precision(.fractionLength(1)))
            checks["cumulativeRateUsesMeasuredInput"] = staticText(rate) == expectedRate
            chooseStatisticsPeriod(1)
            checks["sessionDoesNotInheritTotals"] = await waitFor {
                staticText(rate) == "—" && staticText("settings.cache.completedRequests") == "0" &&
                    ModelCache.shared.statistics.completedRequests == 42
            }
            chooseStatisticsPeriod(0)
            checks["switchingPeriodPreservesTotals"] = await waitFor {
                staticText(rate) == expectedRate && staticText("settings.cache.completedRequests") == "42"
            }
            let reset = press("settings.cache.reset")
            checks["cacheResetAction"] = await waitFor {
                reset && staticText(rate) == "—" && defaults.data(forKey: "usageStatistics.v1") == nil
            }
            checks["streamingToggleSavesImmediately"] = press("settings.streaming") && !isolatedStore.configuration.streaming
            _ = press("settings.streaming")
            checks["streamingReenabled"] = isolatedStore.configuration.streaming
            editor.draft.apiBaseURL = "https://gateway.example/v1"
            checks["chatSelection"] = press("settings.api.chatCompletions") && isolatedStore.configuration.apiMode == .chatCompletions
            checks["customChatThinkingOption"] = await waitFor {
                accessibilityElement(in: preview, identifier: "settings.thinking") != nil &&
                    isolatedStore.configuration.streaming
            }
            checks["customChatCacheControls"] = await waitFor {
                accessibilityElement(in: preview, identifier: "settings.sharedDocumentPrefix") != nil &&
                accessibilityElement(in: preview, identifier: "settings.includeStreamUsage") != nil &&
                isolatedStore.configuration.sharedDocumentPrefix
            }
            checks["customChatUsageOptIn"] = !isolatedStore.configuration.includeStreamUsage &&
                press("settings.includeStreamUsage") && isolatedStore.configuration.includeStreamUsage
            _ = press("settings.streaming")
            checks["nonStreamingHidesUsageOption"] = await waitFor {
                accessibilityElement(in: preview, identifier: "settings.includeStreamUsage") == nil &&
                isolatedStore.configuration.includeStreamUsage && !isolatedStore.configuration.streaming
            }
            _ = press("settings.streaming")
            checks["streamingRestoresUsageOption"] = await waitFor {
                accessibilityElement(in: preview, identifier: "settings.includeStreamUsage") != nil
            }
            _ = press("settings.includeStreamUsage")
            editor.draft.apiBaseURL = "https://api.openai.com/v1"
            checks["openAIChatCacheControls"] = await waitFor {
                accessibilityElement(in: preview, identifier: "settings.sharedDocumentPrefix") != nil &&
                accessibilityElement(in: preview, identifier: "settings.includeStreamUsage") == nil
            }
            checks["chatPrefixOptOut"] = press("settings.sharedDocumentPrefix") && !isolatedStore.configuration.sharedDocumentPrefix
            checks["prefixOffHidesShortText"] = await waitFor {
                accessibilityElement(in: preview, identifier: "settings.includeShortText") == nil
            }
            editor.draft.apiBaseURL = "https://gateway.example/v1"
            _ = press("settings.api.responses")
            editor.draft.model = ""; editor.flush()
            checks["englishValidationErrorVisible"] = await waitFor {
                editor.error == "Enter a model name." && accessibilityElement(in: preview, identifier: "settings.error") != nil
            }
            editor.draft.model = "local-model"; editor.flush()
            _ = press("settings.section.reading")
            checks["englishReadingLabelsRendered"] = await waitFor { label(preview, "settings.copyFallback") == "Read via Clipboard" }
            snapshot(preview, name: "settings-reading-en.png", includeFrame: true)
            _ = press("settings.section.general")
            _ = await waitFor { accessibilityElement(in: preview, identifier: "settings.language.zh-Hans") != nil }
            checks["languageSwitchBackPreservesCustomPreset"] = press("settings.language.zh-Hans") &&
                isolatedStore.configuration.language == .simplifiedChinese && isolatedStore.configuration.presets.last == custom &&
                isolatedStore.configuration.presets.first?.name == "🌐 翻译"
            _ = press("settings.section.connection")
            checks["chineseCacheScopeDetail"] = await waitFor {
                staticText("settings.cache.scopeDetail") == L10n.string(.cacheNoteDetail, language: .simplifiedChinese)
            }
            snapshot(preview, name: "settings-connection-zh.png", includeFrame: true)
            await snapshotCacheSettings("zh")
            checks["chineseAssistantPresetAvailable"] =
                isolatedStore.configuration.presets[3].name == "🤖 助手" &&
                statusItem.menu?.items.contains(where: { $0.title == "🤖 助手    ⌃⌥`" }) == true &&
                note.model.availablePresets.contains(where: { $0.id == Preset.defaults[3].id && $0.name == "🤖 助手" })
            checks["chineseApplicationTitleAndNoStatusTooltip"] = preview.title == "大爆炸设置" && note.window?.title == "大爆炸 · 📝 总结" &&
                statusItem.button != nil && statusItem.button?.toolTip == nil &&
                statusItem.button?.accessibilityLabel() == "大爆炸"
            checks["menuAndExistingNoteSwitchBack"] = statusItem.menu?.items.contains(where: { $0.title == "设置…" }) == true &&
                note.model.displayedPresetName == "📝 总结" && note.model.displayedState == "已完成"
            if let window = note.window {
                checks["noteCopyLabelSwitchesBack"] = await waitFor { label(window, "sticky.copy") == "复制完整结果（Markdown）" }
            }
            _ = press("settings.section.presets")
            checks["chineseDirectInputSwitchesPreserveSavedValues"] = await waitFor {
                label(preview, translationDirectInput) == "🌐 翻译的直接输入" &&
                    label(preview, assistantDirectInput) == "🤖 助手的直接输入" &&
                    isolatedStore.configuration.presets[0].directInput && isolatedStore.configuration.presets[3].directInput
            }
            checks["chineseCustomReasoningLabel"] = label(preview, overrideID) == "🌐 翻译的独立推理设置"
            _ = press(overrideID)
            checks["chineseCustomReasoningRetained"] = await waitFor {
                isolatedStore.configuration.presets[0].customReasoning &&
                    isolatedStore.configuration.presets[0].reasoning.effort == .none &&
                    accessibilityElement(in: preview, identifier: effortID) != nil
            }
            snapshot(preview, name: "settings-presets-zh.png", includeFrame: true)
            // Exercise the final deletion through the actual settings button and reload the isolated store.
            editor.draft.presets = [custom]
            let lastDeleteID = "settings.preset.\(custom.id).delete"
            _ = await waitFor { accessibilityElement(in: preview, identifier: overrideID) == nil }
            checks["deleteLastPreset"] = press(lastDeleteID) && isolatedStore.configuration.presets.isEmpty &&
                SettingsStore(defaults: defaults).configuration.presets.isEmpty && note.model.availablePresets.isEmpty &&
                statusItem.menu?.items.contains(where: { $0.title == "My Custom Action    ⌃⌥K" }) == false
            _ = await waitFor { accessibilityElement(in: preview, identifier: "settings.preset.undoDelete") != nil }
            checks["undoLastPresetDeletion"] = press("settings.preset.undoDelete") &&
                isolatedStore.configuration.presets == [custom]
            _ = await waitFor { accessibilityElement(in: preview, identifier: lastDeleteID) != nil }
            checks["restoreDefaultsFromEmpty"] = press(lastDeleteID) && isolatedStore.configuration.presets.isEmpty &&
                press("settings.preset.restore") && isolatedStore.configuration.presets == Preset.defaults
            let productionController = LoginItemService.controller()
            let realStatus = productionController.status
            checks["packagedApplicationSupportsLoginRegistration"] = productionController.canToggle
            finish(checks, realStatus: String(describing: realStatus))
        }
    }
    private func runSelectionTest() {
        // Local cross-app verification: no settings writes, keychain/API access, or sticky creation.
        guard let path = argument("--report"), let fixturePath = argument("--selection-fixture"),
              let expected = try? String(contentsOfFile: fixturePath, encoding: .utf8) else { NSApp.terminate(nil); return }
        func digest(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
        func save(_ report: [String: Any]) {
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
            }
        }
        var preset = Preset.defaults[0]
        preset.shortcut = .init(keyCode: 25, modifiers: 6144, label: "⌃⌥9")
        guard let targetPID = argument("--target-pid").flatMap(Int32.init), targetPID > 0 else { NSApp.terminate(nil); return }
        var captured = false
        hotKeys.onInvoke = { [weak self] invocation in
            guard let self, !captured else { return }
            captured = true
            let release = invocation.keyRelease
            let workspacePID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
            let started = ProcessInfo.processInfo.systemUptime
            let reader = SelectionReader(expectedTargetPID: targetPID)
            reader.prepare(expectedWorkspacePID: workspacePID)
            Task { @MainActor in
                var observations: [[String: Any]] = []
                var report: [String: Any] = ["ready": true, "expectedSHA256": digest(expected), "modelRequests": 0]
                do {
                    let capture = try await reader.capture(copyFallback: !CommandLine.arguments.contains("--no-copy-fallback"),
                        triggerKeyCode: release?.code, expectedWorkspacePID: workspacePID,
                        waitForKeyRelease: { report["releaseDelivered"] = await release?.wait() == true },
                        onClipboardPhase: self.clipboardPhase,
                        onCopiedClipboard: { copy in
                        let exact = copy.text?.utf8.elementsEqual(expected.utf8) == true
                        var observation: [String: Any] = ["types": copy.types, "textMatchesFixture": exact,
                            "dataBytes": copy.customData.mapValues(\.count)]
                        // Only save metadata produced while copying our exact known fixture.
                        if exact { observation["fixtureMetadataBase64"] = copy.customData.mapValues { $0.base64EncodedString() } }
                        if observations.count < 3 { observations.append(observation) }
                        else { observations[2] = observation }
                    })
                    let text: String
                    switch capture {
                    case .automatic(let result): text = result; report["disposition"] = "automatic"
                    case .review(let result): text = result; report["disposition"] = "review"
                    }
                    let matches = text.utf8.elementsEqual(expected.utf8)
                    let current = await reader.sourceIsCurrent()
                    report["sourceStillCurrent"] = current
                    report["textMatchesFixture"] = matches
                    if matches { report["actualSHA256"] = digest(text) }
                    report["actualUTF8Bytes"] = text.utf8.count
                    report["success"] = matches && current
                } catch {
                    report["success"] = false
                    report["error"] = error.localizedDescription
                }
                report["millisecondsFromShortcut"] = (ProcessInfo.processInfo.systemUptime - started) * 1000
                report["clipboardObservations"] = observations
                save(report)
                NSApp.terminate(nil)
            }
        }
        do {
            try hotKeys.register([preset])
            save(["ready": true, "shortcut": preset.shortcut.label, "trusted": SelectionReader.isTrusted, "modelRequests": 0])
        } catch { save(["ready": false, "error": error.localizedDescription]); NSApp.terminate(nil) }
    }
    private func runStickySelectionTest() {
        // Own two local test processes. No live API, keychain, TCC, or settings writes.
        store.configuration = Configuration(language: .simplifiedChinese)
        guard let path = argument("--report"), let fixturePath = argument("--fixture-app") else { NSApp.terminate(nil); return }
        let folder = URL(fileURLWithPath: path).deletingLastPathComponent()
        let ready = folder.appendingPathComponent("external-fixture-\(UUID().uuidString).json")
        let previouslyFrontmost = NSWorkspace.shared.frontmostApplication
        let previousMouse = NSEvent.mouseLocation
        let fixture = Process()
        fixture.executableURL = URL(fileURLWithPath: fixturePath).appendingPathComponent("Contents/MacOS/ExternalSelectionFixture")
        fixture.arguments = ["--ready", ready.path]
        var checks: [String: Bool] = [:]
        var problem: String?
        var diagnostics: [String: Any] = [:]
        var nativeMouseDownCount = 0
        var nativeMouseUpCount = 0
        var nativeKeyDownCount = 0
        var nativeKeyUpCount = 0
        let inputSource = CGEventSource(stateID: .combinedSessionState)
        let eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .keyDown, .keyUp]) { event in
            switch event.type {
            case .leftMouseDown: nativeMouseDownCount += 1
            case .leftMouseUp: nativeMouseUpCount += 1
            case .keyDown where event.keyCode == 25: nativeKeyDownCount += 1
            case .keyUp where event.keyCode == 25: nativeKeyUpCount += 1
            default: return event
            }
            fputs("note-event type=\(event.type.rawValue) windowNumber=\(event.windowNumber) keyCode=\(event.type == .keyDown || event.type == .keyUp ? event.keyCode : 0) modifiers=\(event.modifierFlags.rawValue)\n", stderr)
            return event
        }
        func finish() {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            try? hotKeys.register([]); bindPresetActions(nil)
            closeAll()
            if fixture.isRunning { fixture.terminate() }
            previouslyFrontmost?.activate(options: [])
            if let primary = NSScreen.screens.first {
                CGWarpMouseCursorPosition(CGPoint(x: previousMouse.x, y: primary.frame.maxY - previousMouse.y))
            }
            var report: [String: Any] = checks
            report["passed"] = !checks.isEmpty && checks.values.allSatisfy { $0 } && problem == nil
            report["macOS"] = ProcessInfo.processInfo.operatingSystemVersionString
            diagnostics["nativeMouseDownCount"] = nativeMouseDownCount
            diagnostics["nativeMouseUpCount"] = nativeMouseUpCount
            diagnostics["nativeKeyDownCount"] = nativeKeyDownCount
            diagnostics["nativeKeyUpCount"] = nativeKeyUpCount
            report["diagnostics"] = diagnostics
            report["scope"] = self.fixtureBaseURL != nil ?
                "Owned external selection, preset invocation, production AX capture and streaming to a loopback fixture. Synthetic credential, no saved settings or live model." :
                "Packaged application, nonactivating panel selection and direct input, separate frontmost fixture, posted physical key events, Carbon handler, simulated model start. No API or user data writes."
            if let problem { report["error"] = problem }
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
            }
            NSApp.terminate(nil)
        }
        do { try fixture.run() } catch { problem = error.localizedDescription; finish(); return }
        Task { @MainActor in
            checks["externalFixtureIsFrontmost"] = await waitFor {
                FileManager.default.fileExists(atPath: ready.path) && NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier
            }
            guard checks["externalFixtureIsFrontmost"] == true else { problem = "Fixture did not acquire foreground"; finish(); return }
            if let base = fixtureBaseURL {
                // Exercise the real trigger through HTTP, without forwarding anything
                // except the exact owned fixture text to the local server.
                defer { finish() }
                let shortcut = Shortcut(keyCode: 25, modifiers: UInt32(cmdKey | controlKey | optionKey | shiftKey), label: "Test ⌃⌥⇧⌘9")
                let viaSearch = CommandLine.arguments.contains("--via-search")
                let preset = Preset(name: "Fixture", prompt: "fixture-selection", shortcut: viaSearch ? .unbound : shortcut)
                var config = Configuration(language: .simplifiedChinese)
                config.apiBaseURL = base
                config.model = "test-model"
                config.copyFallback = false
                config.presets = [preset]
                store.configuration = config
                var starts = 0
                var result: StickyWindow?
                bindPresetActions { received in
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier else { return }
                    self.beginTrigger(received, readKey: { "" }, readAutomaticKey: { await Task.yield(); return "" },
                        expectedTargetPID: fixture.processIdentifier,
                        start: { note, configuration, key in
                            starts += 1
                            guard note.model.source == "外部原始选区", note.model.preset == preset,
                                  configuration == config, key.isEmpty else { return }
                            result = note
                            note.model.start(configuration: configuration, key: key)
                        }, failure: { problem = $0 })
                }
                do {
                    let viaMenu = CommandLine.arguments.contains("--via-menu")
                    if viaSearch {
                        rebuildMenu()
                        if let menu = statusItem.menu, let index = menu.items.firstIndex(where: { $0.action == #selector(searchPresets) }) {
                            menu.performActionForItem(at: index)
                            checks["externalSearchPreservesForeground"] = await waitFor {
                                self.searchPanel.isKeyWindow && NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier
                            }
                            if checks["externalSearchPreservesForeground"] == true {
                                self.searchPanel.submitFixtureSearch("Fixt")
                            }
                        }
                    } else if viaMenu {
                        rebuildMenu()
                        if let menu = statusItem.menu, let index = menu.items.firstIndex(where: { $0.representedObject as? UUID == preset.id }) {
                            menu.performActionForItem(at: index)
                        } else { checks["externalMenuContainsPreset"] = false }
                    } else {
                        try hotKeys.register([preset])
                        await postShortcut()
                    }
                    checks[viaSearch ? "externalSearchStreamsResult" : viaMenu ? "externalMenuStreamsResult" : "externalShortcutStreamsResult"] = await waitFor {
                        result?.model.state == .statusCompleted && result?.model.output == "你好 🌍\n流式完成"
                    }
                    checks["externalSelectionStartsOnce"] = starts == 1 && result != nil
                    checks["externalFocusPreserved"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier
                } catch { problem = error.localizedDescription }
                return
            }
            let sticky = createSticky(preset: .defaults[0], source: "触发旧便签时的原始输入")
            sticky.model.output = "便签中的 **新输入 🌍**，请继续处理这段文字。"
            sticky.showWindow(nil); sticky.window?.orderFrontRegardless()
            _ = await waitFor { sticky.outputView != nil }
            guard let window = sticky.window, let textView = sticky.outputView else {
                problem = "Native output missing"; finish(); return
            }
            guard await waitFor({ textView.ready && textView.renderingComplete && textView.renderedSource == sticky.model.output }) else {
                problem = "Native output did not finish initial rendering"; finish(); return
            }
            try? await Task.sleep(for: .milliseconds(150))
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(textView)
            // A real click exercises the nonactivating panel's keyboard-focus path.
            let point = window.convertPoint(toScreen: textView.convert(NSPoint(x: 8, y: 8), to: nil))
            diagnostics["noteWindowNumber"] = window.windowNumber
            diagnostics["noteWindowFrame"] = NSStringFromRect(window.frame)
            diagnostics["textVisibleRect"] = NSStringFromRect(textView.visibleRect)
            diagnostics["textFrame"] = NSStringFromRect(textView.frame)
            diagnostics["screenPoint"] = NSStringFromPoint(point)
            diagnostics["hitWindowNumber"] = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
            if let primary = NSScreen.screens.first, let source = inputSource {
                let position = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
                diagnostics["quartzPoint"] = NSStringFromPoint(position)
                CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: position, mouseButton: .left)?.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(60))
                CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: position, mouseButton: .left)?.post(tap: .cghidEventTap)
            }
            try? await Task.sleep(for: .milliseconds(150))
            let selected = "新输入 🌍"
            textView.setSelectedRange((textView.renderedText as NSString).range(of: selected))
            try? await Task.sleep(for: .milliseconds(80))
            checks["fixtureRemainsFrontmostWithNoteFocused"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier
            checks["nonactivatingPanelOwnsNativeSelection"] = window.isKeyWindow && textView.isOutputFocused &&
                window.styleMask.contains(.nonactivatingPanel) && NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier
            diagnostics["noteIsKeyWindow"] = window.isKeyWindow
            diagnostics["noteOwnsFirstResponder"] = textView.isOutputFocused
            diagnostics["noteAppIsActive"] = NSApp.isActive
            diagnostics["frontmostPIDAfterClick"] = NSWorkspace.shared.frontmostApplication?.processIdentifier
            checks["inputPostingIsAuthorized"] = CGPreflightPostEventAccess()
            var child: StickyWindow?
            var failure: String?
            var eventCount = 0
            var releaseCheck: Task<Bool, Never>?
            var credentialReads = 0
            var probe = Preset.defaults[1]
            probe.shortcut = .init(keyCode: 25, modifiers: UInt32(cmdKey | controlKey | optionKey | shiftKey), label: "Test ⌃⌥⇧⌘9")
            sticky.model.reading.sentTo = NoteDestination(store.configuration, credentialRevision: credentialRevision)
            hotKeys.onInvoke = { invocation in
                eventCount += 1
                guard window.isKeyWindow, textView.isOutputFocused else {
                    failure = "Owned note lost keyboard focus"
                    return
                }
                if eventCount == 1, let release = invocation.keyRelease {
                    releaseCheck = Task { await release.wait() }
                }
                self.beginTrigger(invocation, readKey: {
                    credentialReads += 1
                    return "local-fixture-key"
                }, start: { note, _, _ in
                    child = note; note.model.output = "链式处理已启动"
                }, failure: { failure = $0 })
            }
            func postShortcut() async {
                guard let source = inputSource,
                      let down = CGEvent(keyboardEventSource: source, virtualKey: 25, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: 25, keyDown: false) else { return }
                // Post complete modifier transitions as required by CGEventCreateKeyboardEvent.
                let modifiers: [(CGKeyCode, CGEventFlags)] = [(55, .maskCommand), (59, .maskControl), (58, .maskAlternate), (56, .maskShift)]
                var flags: CGEventFlags = []
                for (code, flag) in modifiers {
                    flags.insert(flag)
                    let modifier = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
                    modifier?.flags = flags; modifier?.post(tap: .cghidEventTap)
                    try? await Task.sleep(for: .milliseconds(30))
                }
                down.flags = flags; up.flags = flags
                diagnostics["flagsBeforeShortcut"] = CGEventSource.flagsState(.combinedSessionState).rawValue
                diagnostics["carbonModifiersBeforeShortcut"] = GetCurrentKeyModifiers()
                down.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(60))
                up.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(60))
                for (code, flag) in modifiers.reversed() {
                    flags.remove(flag)
                    let modifier = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
                    modifier?.flags = flags; modifier?.post(tap: .cghidEventTap)
                    try? await Task.sleep(for: .milliseconds(30))
                }
            }
            do {
                try hotKeys.register([probe])
                await postShortcut()
                _ = await waitFor { child != nil || failure != nil }
                checks["physicalHotkeyReachesCarbonHandler"] = eventCount == 1
                checks["physicalReleaseWakesWaiterWithoutRetriggering"] = await releaseCheck?.value == true && eventCount == 1
                diagnostics["carbonCountAfterSelection"] = eventCount
                diagnostics["selectionTriggerFailure"] = failure
                checks["newNoteUsesOwnRenderedSelection"] = child?.model.source == selected && child?.model.preset.id == probe.id
                checks["neitherOriginalInputIsReused"] = child?.model.source != sticky.model.source && child?.model.source != "外部原始选区" && child != nil
                snapshot(child?.window, name: "nonactivating-chained-note.png")
                child?.window?.close(); child = nil; failure = nil
                window.makeKeyAndOrderFront(nil); window.makeFirstResponder(textView)
                let readsBeforeChange = credentialReads
                credentialDidChange()
                beginTrigger(PresetInvocation(id: probe.id), readKey: {
                    credentialReads += 1
                    return "local-fixture-key"
                }, start: { note, _, _ in child = note }, failure: { failure = $0 })
                _ = await waitFor { child != nil || failure != nil || self.stickies.values.contains { $0.model.awaitingInput } }
                let review = stickies.values.first { $0.model.awaitingInput }
                checks["oldNoteSelectionNeedsReviewBeforeKeyRead"] = review?.model.draft == selected &&
                    review?.model.captureHint == .inputServiceChanged && credentialReads == readsBeforeChange &&
                    failure == nil && child == nil
                review?.window?.close()
                child?.window?.close(); child = nil; failure = nil
                sticky.model.reading.sentTo = NoteDestination(store.configuration, credentialRevision: credentialRevision)
                window.makeKeyAndOrderFront(nil); window.makeFirstResponder(textView)
                textView.setSelectedRange((textView.renderedText as NSString).range(of: selected))
                _ = await waitFor { textView.selectedText == selected && textView.isOutputFocused }
                // Reproduce a different selection in the same key window during
                // an asynchronous credential lookup, without touching Keychain.
                var changedWhileReading = false
                var staleStarts = 0
                let originalCount = stickies.count
                let replacement = "请继续处理"
                beginTrigger(PresetInvocation(id: probe.id), readKey: { "local-fixture-key" }, readAutomaticKey: {
                    textView.setSelectedRange((textView.renderedText as NSString).range(of: replacement))
                    changedWhileReading = await self.waitFor { textView.selectedText == replacement && textView.isOutputFocused }
                    return "local-fixture-key"
                }, start: { _, _, _ in staleStarts += 1 }, failure: { failure = $0 })
                let discarded = await waitFor { changedWhileReading && self.stickies.count == originalCount }
                checks["sameNoteReselectionDuringCredentialLookupCancelsDelivery"] =
                    discarded && staleStarts == 0 && failure == nil && window.isKeyWindow && textView.isOutputFocused
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                try? await Task.sleep(for: .milliseconds(80))
                await postShortcut()
                _ = await waitFor { failure != nil || self.stickies.values.contains { $0.model.awaitingInput } }
                let draft = self.stickies.values.first { $0.model.awaitingInput }
                checks["emptySelectionOpensDraftWithoutForeignText"] = eventCount == 2 && failure == nil && child == nil &&
                    draft?.model.source.isEmpty == true && draft?.model.draft.isEmpty == true
                draft?.window?.close()
                checks["foreignAppStaysFrontmostAfterChaining"] = NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier
                diagnostics["carbonCountAfterEmptySelection"] = eventCount
                diagnostics["emptyTriggerFailure"] = failure

                probe.directInput = true
                store.configuration.presets = [probe, Preset.defaults[0]]
                try hotKeys.register([probe])
                window.makeKeyAndOrderFront(nil); window.makeFirstResponder(textView)
                textView.setSelectedRange((textView.renderedText as NSString).range(of: selected))
                _ = await waitFor { textView.selectedText == selected }
                checks["sourceHasSelectionBeforeDirectInput"] = (try? await sticky.selectedOutputTextSnapshot()) == selected
                let readsBeforeDirectInput = credentialReads
                await postShortcut()
                _ = await waitFor { eventCount >= 3 }
                let direct = stickies.values.first { $0.model.awaitingInput }
                checks["directInputHotkeyOpensBlankNoteWithoutProcessingSelection"] = eventCount == 3 && failure == nil && child == nil &&
                    direct?.model.preset.id == probe.id && direct?.model.source.isEmpty == true && direct?.model.draft.isEmpty == true &&
                    direct?.model.capturingSelection == false && credentialReads == readsBeforeDirectInput
                if let direct {
                    checks["directInputFocusesNativeEditorWithoutActivatingApp"] = await waitFor {
                        direct.window?.isKeyWindow == true &&
                            (direct.window?.firstResponder as? NSTextView)?.accessibilityIdentifier() == "sticky.input" &&
                            NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.processIdentifier
                    }
                    snapshot(direct.window, name: "direct-input-note.png")
                    let question = "直接输入的问题？"
                    let editor = direct.window?.firstResponder as? NSTextView
                    editor?.setMarkedText("输入中", selectedRange: NSRange(location: 3, length: 0),
                                          replacementRange: NSRange(location: 0, length: 0))
                    let marked = editor?.markedRange()
                    let noteCount = stickies.count
                    var accidentalRequests = 0
                    beginTrigger(PresetInvocation(id: Preset.defaults[0].id), readKey: { credentialReads += 1; return "" },
                                 start: { _, _, _ in accidentalRequests += 1 }, failure: { failure = $0 })
                    await Task.yield()
                    checks["selectionHotkeyPreservesLocalComposition"] = !reading && stickies.count == noteCount &&
                        direct.window?.isKeyWindow == true && direct.window?.firstResponder === editor &&
                        editor?.hasMarkedText() == true && editor?.markedRange() == marked && editor?.string == "输入中" &&
                        accidentalRequests == 0 && credentialReads == readsBeforeDirectInput && failure == nil
                    editor?.insertText(question, replacementRange: marked ?? NSRange(location: NSNotFound, length: 0))
                    checks["directInputWaitsForSubmit"] = direct.model.draft == question && child == nil && credentialReads == readsBeforeDirectInput
                    direct.model.submit?()
                    checks["directInputSubmitsOnlyTypedText"] = child === direct && child?.model.source == question &&
                        credentialReads == readsBeforeDirectInput + 1
                }
            } catch { problem = error.localizedDescription }
            finish()
        }
    }

    private func snapshot(_ window: NSWindow?, name: String, includeFrame: Bool = false) {
        guard let view = includeFrame ? window?.contentView?.superview : window?.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds),
              let reportURL else { return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if let data = bitmap.representation(using: .png, properties: [:]) {
            let url = reportURL.deletingLastPathComponent().appendingPathComponent(name)
            try? data.write(to: url)
        }
    }

    private func titlebarHasSurface(_ window: NSWindow) -> Bool {
        guard let view = window.contentView?.superview, let bitmap = renderedBitmap(view) else { return false }
        let x = Int((view.bounds.width - 55) * CGFloat(bitmap.pixelsWide) / view.bounds.width)
        let y = Int(14 * CGFloat(bitmap.pixelsHigh) / view.bounds.height)
        return (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.15
    }
    private struct NativeAccessibleElement {
        let object: NSObject
        func accessibilityPerformPress() -> Bool {
            let selector = NSSelectorFromString("accessibilityPerformPress")
            guard object.responds(to: selector) else { return false }
            typealias Action = @convention(c) (AnyObject, Selector) -> ObjCBool
            return unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector).boolValue
        }
        func accessibilityFrame() -> NSRect {
            let selector = NSSelectorFromString("accessibilityFrame")
            guard object.responds(to: selector) else { return .zero }
            typealias Frame = @convention(c) (AnyObject, Selector) -> NSRect
            return unsafeBitCast(object.method(for: selector), to: Frame.self)(object, selector)
        }
    }
    private func accessibilityElement(in root: Any, identifier: String) -> NativeAccessibleElement? {
        // SwiftUI nodes implement the public selectors without declaring NSAccessibilityProtocol.
        guard let object = root as? NSObject else { return nil }
        let idSelector = NSSelectorFromString("accessibilityIdentifier")
        if object.responds(to: idSelector), object.perform(idSelector)?.takeUnretainedValue() as? String == identifier {
            return NativeAccessibleElement(object: object)
        }
        let childrenSelector = NSSelectorFromString("accessibilityChildren")
        guard object.responds(to: childrenSelector),
              let children = object.perform(childrenSelector)?.takeUnretainedValue() as? [Any] else { return nil }
        for child in children {
            if let found = accessibilityElement(in: child, identifier: identifier) { return found }
        }
        return nil
    }
    private func darkFieldHasSurface(_ window: NSWindow, identifier: String) -> Bool {
        guard let element = accessibilityElement(in: window, identifier: identifier),
              let view = window.contentView?.superview, let bitmap = renderedBitmap(view) else { return false }
        let frame = element.accessibilityFrame()
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        // Read empty padding at the trailing edge, away from text and focus outlines.
        let x = Int((frame.maxX - window.frame.minX - 10) * scale)
        let y = Int((window.frame.maxY - frame.midY) * scale)
        guard x >= 0, y >= 0, x < bitmap.pixelsWide, y < bitmap.pixelsHigh,
              let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
        return color.alphaComponent > 0.9 && max(color.redComponent, color.greenComponent, color.blueComponent) < 0.45
    }
    private func cornersAreTransparent(_ window: NSWindow?) -> Bool {
        guard let view = window?.contentView?.superview, let bitmap = renderedBitmap(view) else { return false }
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let offsets: [(CGFloat, CGFloat)] = [(0.5, 0.5), (5, 0.5), (0.5, 5), (8, 0.5), (0.5, 8)]
        for (dx, dy) in offsets {
            let x = Int(dx * scale), y = Int(dy * scale)
            for point in [(x, y), (bitmap.pixelsWide - 1 - x, y), (x, bitmap.pixelsHigh - 1 - y),
                          (bitmap.pixelsWide - 1 - x, bitmap.pixelsHigh - 1 - y)] {
                if (bitmap.colorAt(x: point.0, y: point.1)?.alphaComponent ?? 1) > 0.1 { return false }
            }
        }
        return true
    }
    private func renderedBitmap(_ view: NSView) -> NSBitmapImageRep? {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap
    }
    private func clipsRectangularHighlight(_ window: NSWindow?) -> Bool {
        guard let frame = window?.contentView?.superview else { return false }
        frame.wantsLayer = true
        frame.layoutSubtreeIfNeeded()
        guard let layer = frame.layer else { return false }
        // Model AppKit's rectangular active-window outline at the outer frame boundary.
        // Rendering the actual frame layer tests clipping even when cacheDisplay omits WindowServer chrome.
        let highlight = CALayer()
        highlight.frame = layer.bounds
        highlight.borderWidth = 2
        highlight.borderColor = NSColor.systemBlue.cgColor
        layer.addSublayer(highlight)
        defer { highlight.removeFromSuperlayer() }
        let width = Int(ceil(layer.bounds.width)), height = Int(ceil(layer.bounds.height))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        layer.render(in: context)
        guard let image = context.makeImage() else { return false }
        let bitmap = NSBitmapImageRep(cgImage: image)
        return [(1, 1), (width - 2, 1), (1, height - 2), (width - 2, height - 2)].allSatisfy {
            (bitmap.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? 1) < 0.1
        }
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    private func sidebarDividerIsContinuous(_ window: NSWindow) -> Bool {
        guard let view = window.contentView?.superview, let bitmap = renderedBitmap(view) else { return false }
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        func sample(_ x: CGFloat, _ y: CGFloat) -> NSColor? {
            bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)
        }
        guard let line = sample(150.5, 40), let top = sample(150.5, 10),
              let left = sample(148, 10), let right = sample(153, 10) else { return false }
        let difference = abs(top.redComponent - line.redComponent) + abs(top.greenComponent - line.greenComponent) + abs(top.blueComponent - line.blueComponent)
        let contrast = min(abs(top.redComponent - left.redComponent), abs(top.redComponent - right.redComponent))
        return top.alphaComponent > 0.98 && difference < 0.05 && contrast > 0.02
    }
    private func dispatchHotKeyEvent(index: Int, previousID: UInt32? = nil) {
        var event: EventRef?
        if CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), GetCurrentEventTime(), 0, &event) == noErr, let event {
            var id = EventHotKeyID(signature: 0x42424E47, id: previousID ?? hotKeys.registeredID(at: index - 1) ?? 0)
            SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
            SendEventToEventTarget(event, GetApplicationEventTarget())
            ReleaseEvent(event)
        }
    }

    private func checkPresetKeyboardShortcuts() async -> [String: Bool] {
        var checks = checkHotKeyRegistration()
        checks.merge(searchPanel.verifySearch()) { _, new in new }
        let defaults = Preset.defaults(for: .english)
        checks["defaultPresetShortcutMappings"] = defaults.map(\.shortcut.keyCode) == [18, 19, 20, UInt32(kVK_ANSI_Grave)] &&
            defaults.map(\.shortcut.modifiers) == Array(repeating: UInt32(controlKey | optionKey), count: 4) &&
            defaults.map(\.shortcut.label) == ["⌃⌥1", "⌃⌥2", "⌃⌥3", "⌃⌥`"] &&
            defaults.map(\.builtIn) == [.translate, .explain, .summarize, .assistant]
        // Keep everyday registrations untouched; only the fixture's modifiers change.
        let probes = defaults.map { preset in
            var probe = preset
            probe.shortcut.modifiers |= UInt32(cmdKey | shiftKey)
            return probe
        }
        var received: [UUID] = []
        hotKeys.onInvoke = { received.append($0.id) }
        defer { try? hotKeys.register([]); hotKeys.onInvoke = nil }
        do {
            try hotKeys.register(probes)
            checks["allPresetShortcutsRegister"] = true
            guard CGPreflightPostEventAccess() else { return checks }
            for order in [probes, Array(probes.reversed())] {
                try hotKeys.register(order)
                for preset in probes {
                    received.removeAll()
                    for down in [true, false] {
                        let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(preset.shortcut.keyCode), keyDown: down)
                        event?.flags = down ? [.maskControl, .maskAlternate, .maskShift, .maskCommand] : []
                        event?.post(tap: .cghidEventTap)
                    }
                    for _ in 0..<100 {
                        if !received.isEmpty { break }
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                    checks["physicalPreset.\(preset.builtIn!.rawValue).\(order == probes ? "original" : "reordered")"] = received == [preset.id]
                }
            }
        } catch { checks["allPresetShortcutsRegister"] = false }
        return checks
    }

    private func checkHotKeyRegistration() -> [String: Bool] {
        var triggered: Preset?
        let modifiers = UInt32(cmdKey | optionKey | controlKey | shiftKey)
        let probe = Preset(name: "Probe", prompt: "Test", shortcut: .init(keyCode: 79, modifiers: modifiers, label: "Test F18"))
        let occupied = Preset(name: "Occupied", prompt: "Test", shortcut: .init(keyCode: 80, modifiers: modifiers, label: "Test F19"))
        var competitor: EventHotKeyRef?
        var result: [String: Bool] = [:]
        var saved = [probe]
        hotKeys.onInvoke = { triggered = $0.resolve(in: saved) }
        do {
            try hotKeys.register([probe])
            let status = RegisterEventHotKey(occupied.shortcut.keyCode, modifiers,
                                            EventHotKeyID(signature: 0x54455354, id: 99), GetApplicationEventTarget(), 0, &competitor)
            result["nativeHotkeyRegistered"] = status == noErr
            do { try hotKeys.register([probe, occupied]); result["hotkeyConflictRejected"] = false }
            catch { result["hotkeyConflictRejected"] = true }
            dispatchHotKeyEvent(index: 1)
            result["hotkeyRollbackAndEventDispatch"] = triggered?.id == probe.id
            var edited = probe
            edited.name = "Edited"; edited.prompt = "New instructions"
            try hotKeys.register([edited])
            saved = [edited]
            triggered = nil; dispatchHotKeyEvent(index: 1)
            result["autosaveUpdatesHotkeyInstructions"] = triggered == edited
            hotKeys.pause()
            edited.prompt = "Edited while recording"
            try hotKeys.register([edited])
            saved = [edited]
            triggered = nil; dispatchHotKeyEvent(index: 1)
            var pausedProbe: EventHotKeyRef?
            let pausedStatus = RegisterEventHotKey(probe.shortcut.keyCode, modifiers,
                                                  EventHotKeyID(signature: 0x54455354, id: 100), GetApplicationEventTarget(), 0, &pausedProbe)
            result["autosaveDoesNotResumeRecordingHotkeys"] = triggered == nil && pausedStatus == noErr
            if let pausedProbe { UnregisterEventHotKey(pausedProbe) }
            try hotKeys.resume()
            dispatchHotKeyEvent(index: 1)
            result["recordingResumesWithLatestInstructions"] = triggered == edited
            if let competitor { UnregisterEventHotKey(competitor) }
            competitor = nil
            try hotKeys.register([edited, occupied])
            let obsolete = hotKeys.registeredID(at: 0)
            try hotKeys.register([occupied, edited])
            triggered = nil; dispatchHotKeyEvent(index: 1, previousID: obsolete)
            result["reorderedIgnoresQueuedPreviousBinding"] = obsolete != nil && triggered == nil
            saved = [occupied, edited]
            triggered = nil; dispatchHotKeyEvent(index: 1)
            result["reorderedHotkeysDispatchCorrectPreset"] = triggered?.id == occupied.id
            let menuOnly = Preset(name: "Menu Only", prompt: "Fixture", shortcut: .unbound)
            var searches = 0
            hotKeys.onSearch = { searches += 1 }
            defer { hotKeys.onSearch = nil }
            try hotKeys.register([edited, occupied])
            let previousSecond = hotKeys.registeredID(at: 1)
            try hotKeys.register([menuOnly, edited], search: occupied.shortcut)
            triggered = nil; dispatchHotKeyEvent(index: 2, previousID: previousSecond)
            result["searchIgnoresRetiredPresetKey"] = previousSecond != nil && searches == 0 && triggered == nil
            triggered = nil; dispatchHotKeyEvent(index: 1)
            result["unboundDoesNotShiftCarbonIndex"] = triggered == edited && searches == 0
            triggered = nil; dispatchHotKeyEvent(index: 2)
            result["searchShortcutDoesNotDispatchPreset"] = searches == 1 && triggered == nil
            let previousFirst = hotKeys.registeredID(at: 0)
            try hotKeys.register([], search: occupied.shortcut)
            triggered = nil; dispatchHotKeyEvent(index: 1, previousID: previousFirst)
            result["emptyPresetsIgnoreOldHotkeyEvents"] = triggered == nil
        } catch { result["nativeHotkeyRegistered"] = false }
        if let competitor { UnregisterEventHotKey(competitor) }
        try? hotKeys.register([])
        hotKeys.onInvoke = nil
        return result
    }

    private func checkPresetMenu() -> [String: Bool] {
        var checks: [String: Bool] = [:]
        var presets = Preset.defaults
        presets[0].name = presets[1].name
        presets[0].shortcut = .unbound
        presets[1].shortcut = .unbound
        store.configuration.presets = presets
        rebuildMenu()
        guard let menu = statusItem.menu else { return ["menuCreated": false] }
        var invocations: [PresetInvocation] = []
        var reads = 0
        bindPresetActions { invocation in
            invocations.append(invocation)
            self.beginTrigger(invocation, readKey: { reads += 1; return "" },
                              start: { _, _, _ in checks["unexpectedMenuStart"] = false },
                              failure: { _ in checks["unexpectedMenuFailure"] = false })
        }
        defer { bindPresetActions(nil); closeAll() }
        menu.update()
        let rows = menu.items.filter { $0.representedObject is UUID }
        guard rows.compactMap({ $0.representedObject as? UUID }) == presets.map(\.id),
              let firstIndex = menu.items.firstIndex(of: rows[0]), firstIndex > 0 else { return ["presetMenuOrder": false] }
        checks["menuUnboundHasNoShortcut"] = !rows[0].title.contains("⌃") && rows[0].title.contains(presets[0].name)
        checks["duplicateMenuNamesDistinguishable"] = rows[0].title != rows[1].title
        checks["searchAvailable"] = menu.items.first?.action == #selector(searchPresets) && menu.items.first?.isEnabled == true
        checks["closeDisabledWhenEmpty"] = menu.items.first { $0.action == #selector(closeAll) }?.isEnabled == false
        checks["menuPresetsEnabled"] = rows.allSatisfy { $0.isEnabled && $0.keyEquivalent.isEmpty } &&
            !menu.items[firstIndex - 1].isEnabled
        // Retain the old menu across edits. A row must never run another preset
        // occupying the same index, or a deleted preset's previous instructions.
        presets[0].directInput = true
        presets[0].prompt = "Updated"
        store.configuration.presets = [presets[1], presets[0]]
        rebuildMenu()
        menu.performActionForItem(at: firstIndex)
        let note = stickies.values.first
        menu.update()
        checks["closeAvailableWhenOpen"] = menu.items.first { $0.action == #selector(closeAll) }?.isEnabled == true
        checks["menuUsesCurrentPresetByID"] = invocations.map(\.id) == [presets[0].id] &&
            invocations.first?.keyRelease == nil && stickies.count == 1 && note?.model.preset == presets[0] &&
            note?.model.awaitingInput == true && note?.model.draft.isEmpty == true && reads == 0
        closeAll()
        store.configuration.presets = []
        rebuildMenu()
        menu.performActionForItem(at: firstIndex)
        checks["menuIgnoresDeletedPreset"] = invocations.count == 2 && stickies.isEmpty && !reading && reads == 0
        checks["emptyMenuHasNoPresetActions"] = statusItem.menu?.items.first?.action == nil &&
            statusItem.menu?.items.dropFirst().first?.isSeparatorItem == true
        return checks
    }

    /// The settings validation fixture stops at a failing key read. Exercise the
    /// successful native button with the same local server as the notes.
    private func checkConnectionButton(_ configuration: Configuration) async -> [String: Bool] {
        let editor = SettingsEditor(configuration: configuration, hasKey: true, save: { _, _ in }, deleteKey: {})
        let previousApp = NSWorkspace.shared.frontmostApplication
        let preview = SettingsWindow()
        defer {
            preview.close()
            if NSApp.isActive, previousApp?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previousApp?.activate(options: [])
            }
        }
        let previous = ModelCache.shared.statistics.completedRequests
        var reads = 0
        preview.contentView = GlassSurface.wrap(NSHostingView(rootView: SettingsView(editor: editor, demo: {},
            onRecordingChange: { _ in }, readTestKey: {
                reads += 1
                return "local-test-key"
            })), cornerRadius: 12)
        // Match showSettings. A background accessory window can be visible
        // before SwiftUI has exposed the button to Accessibility.
        preview.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        func control(_ suffix: String = "") -> NativeAccessibleElement? {
            accessibilityElement(in: preview, identifier: "settings.testConnection" + suffix)
        }
        let ready = await waitFor { NSApp.isActive && preview.isKeyWindow && control() != nil }
        guard ready, control()?.accessibilityPerformPress() == true else {
            snapshot(preview, name: "connection-button-failure.png", includeFrame: true)
            return ["connection.ready": ready, "connection.button": false]
        }
        let succeeded = await waitFor { control(".success") != nil || control(".error") != nil }
        let confirmed = succeeded && control(".success") != nil && reads == 1 &&
            ModelCache.shared.statistics.completedRequests == previous
        editor.draft.model = "different-model"
        let cleared = await waitFor { control(".success") == nil }
        return ["connection.ready": ready, "connection.button": true,
                "connection.succeedsWithoutCountingUsage": confirmed, "connection.editClearsStatus": cleared]
    }

    private func titleReachable(_ back: NSRect, behind front: NSRect) -> Bool {
        let title = back.divided(atDistance: StickyView.headerHeight, from: .maxYEdge).slice
        let covered = title.intersection(front)
        return covered.isNull || covered.width <= title.width - 24 || covered.height <= title.height / 2
    }

    private func checkNotePlacement(frames: inout [String: String]) -> [String: Bool] {
        guard stickies.isEmpty, let visible = NSScreen.main?.visibleFrame else { return ["placement.ready": false] }
        defer { closeAll() }
        // Clamping a fixed cascade at this corner used to put every title at the same point.
        let anchor = NSPoint(x: visible.maxX - 1, y: visible.minY + 1)
        func open() -> NSWindow? {
            let note = createSticky(preset: .defaults[0], source: "placement", anchor: anchor)
            note.window?.orderFrontRegardless()
            return note.window
        }
        func fits(_ back: NSRect, _ front: NSRect) -> Bool {
            let bounds = visible.insetBy(dx: -1, dy: -1)
            return bounds.contains(back) && bounds.contains(front) && titleReachable(back, behind: front) &&
                (visible.width < 2 * StickyWindow.width + 40 || !back.intersects(front))
        }
        guard let first = open(), let survivor = open() else { return ["placement.open": false] }
        frames["visible"] = NSStringFromRect(visible)
        frames["first"] = NSStringFromRect(first.frame)
        frames["survivor"] = NSStringFromRect(survivor.frame)
        let consecutive = fits(first.frame, survivor.frame)
        first.close()
        guard let replacement = open() else { return ["placement.reopen": false] }
        frames["survivorAfterClose"] = NSStringFromRect(survivor.frame)
        frames["replacement"] = NSStringFromRect(replacement.frame)
        return ["placement.sameAnchor": consecutive, "placement.afterClose": fits(survivor.frame, replacement.frame)]
    }

    private func isAbove(_ target: NSWindow, _ other: NSWindow) -> Bool? {
        let order = NSWindow.windowNumbers(options: [])?.map(\.intValue) ?? []
        guard let first = order.firstIndex(of: target.windowNumber),
              let second = order.firstIndex(of: other.windowNumber) else { return nil }
        return first < second
    }

    private func checkComposerPlacement(frames: inout [String: String]) async -> [String: Bool] {
        guard stickies.isEmpty, let visible = NSScreen.main?.visibleFrame else { return ["placement.ready": false] }
        defer { closeAll() }
        // Reproduce two results 191 pt apart, as seen after a close and a fork.
        // Expanding the upper editor must move neither the lower note nor a user-placed one.
        let anchor = NSPoint(x: visible.midX - 200, y: visible.maxY - min(320, visible.height / 3))
        let upper = createSticky(preset: .defaults[0], source: "", anchor: anchor)
        upper.model.submit = {}
        upper.model.acceptInput("Note layout")
        upper.model.output = "Short answer"
        upper.model.state = .statusCompleted
        guard let window = upper.window else { return ["placement.upper": false] }
        window.orderFrontRegardless()
        let ready = await StickyPresetSwitchVerification.settledOutputLayout(upper, source: upper.model.output)
        let below = NSPoint(x: anchor.x, y: window.frame.maxY - 191)
        let lower = createSticky(preset: .defaults[0], source: "Lower note", anchor: below)
        guard let peer = lower.window else { return ["placement.lower": false] }
        peer.orderFrontRegardless()
        let resting = peer.frame
        frames["upperBefore"] = NSStringFromRect(window.frame)
        frames["lowerBefore"] = NSStringFromRect(resting)
        let stacked = ready && window.frame.minX == resting.minX && !window.frame.intersects(resting)
        upper.model.reading.questionDestination = NoteDestination(store.configuration)
        window.makeKeyAndOrderFront(nil)
        let expanded = await StickyPresetSwitchVerification.settledOutputLayout(upper, source: upper.model.output)
        frames["upperAsking"] = NSStringFromRect(window.frame)
        frames["lowerAfter"] = NSStringFromRect(peer.frame)
        let clears = expanded && window.frame.height > 191 && !window.frame.intersects(peer.frame)

        upper.model.reading.cancelQuestion()
        let collapsed = await StickyPresetSwitchVerification.settledOutputLayout(upper, source: upper.model.output)
        window.setFrameOrigin(NSPoint(x: resting.minX + 35, y: resting.maxY + 12))
        let placed = window.frame
        let unpinned = accessibilityElement(in: window, identifier: "sticky.pin")?.accessibilityPerformPress() == true
        peer.makeKeyAndOrderFront(nil)
        let separate = unpinned && window.level == .normal && !placed.intersects(resting)
        upper.model.reading.questionDestination = NoteDestination(store.configuration)
        upper.revealForReading()
        let reopened = await StickyPresetSwitchVerification.settledOutputLayout(upper, source: upper.model.output)
        let revealed = await waitFor(attempts: 50) {
            window.isKeyWindow && window.frame.intersects(peer.frame) && self.isAbove(window, peer) == true
        }
        frames["manualBefore"] = NSStringFromRect(placed)
        frames["manualAsking"] = NSStringFromRect(window.frame)
        let temporarilyRaised = separate && revealed && !upper.model.pinned
        let pinned = accessibilityElement(in: window, identifier: "sticky.pin")?.accessibilityPerformPress() == true
        peer.makeKeyAndOrderFront(nil)
        return ["placement.stacked": stacked, "placement.composerClearsLowerTitle": clears,
                "placement.composerPreservesNeighbor": peer.frame == resting,
                "placement.unpinnedComposerVisibleAfterGrowth": temporarilyRaised,
                "placement.manualPinSurvivesFocusChange": pinned && upper.model.pinned && window.level == .floating,
                "placement.respectsManualMove": collapsed && reopened && window.frame.height > placed.height &&
                    window.frame.minX == placed.minX && window.frame.maxY == placed.maxY]
    }

    private func runIntegrationTest() {
        Task { @MainActor in
            var checks = checkPresetMenu()
            var configuration = Configuration()
            configuration.model = "test-model"
            guard let fixtureBaseURL else { NSApp.terminate(nil); return }
            configuration.apiBaseURL = fixtureBaseURL
            store.configuration = configuration
            checks.merge(await checkConnectionButton(configuration)) { $0 && $1 }
            var placementFrames: [String: String] = [:]
            checks.merge(checkNotePlacement(frames: &placementFrames)) { $0 && $1 }
            checks.merge(await checkComposerPlacement(frames: &placementFrames)) { $0 && $1 }
            // Exercise late completions in the production coordinator with an
            // isolated credential provider and a request counter.
            for scenario in ["close", "manual", "manualSubmit", "reselect", "rotateKey", "clipboard",
                             "editBeforeKey", "editPreset", "deletePreset", "reasoning", "presetModel", "rename", "switch",
                             "directBeforeKey", "directAfterKey"] {
                store.configuration = configuration
                var reads = 0, starts = 0, observationEnds = 0
                let label = "capture." + scenario
                do {
                    let note = try await prepareTriggeredSticky(configuration.presets[0], context: triggerContext, selection: {
                        if scenario == "editBeforeKey" { self.store.configuration.presets[0].prompt += " (edited)" }
                        if scenario == "directBeforeKey" {
                            self.stickies.values.first { $0.model.capturingSelection }?.model.selectPreset?(configuration.presets[3].id)
                        }
                        return scenario == "clipboard" ? .review("fixture") : .automatic("fixture")
                    }, readKey: { "local-test-key" }, readAutomaticKey: {
                        reads += 1
                        await Task.yield()
                        let pending = self.stickies.values.first { $0.model.capturingSelection }
                        if scenario == "close" { pending?.window?.close() }
                        if scenario == "manual" || scenario == "manualSubmit" {
                            pending?.beginManualInput()
                            pending?.model.draft = "manual draft"
                            if scenario == "manualSubmit" { pending?.model.submit?() }
                        }
                        if ["close", "manual", "manualSubmit"].contains(scenario) {
                            checks[label + ".observationEndedBeforeKeyReturned"] = observationEnds == 1
                        }
                        if scenario == "rotateKey" { self.credentialDidChange() }
                        if scenario == "editPreset" { self.store.configuration.presets[0].prompt += " (edited)" }
                        if scenario == "deletePreset" { self.store.configuration.presets.removeFirst() }
                        if scenario == "reasoning" { self.store.configuration.reasoningEffort = .high }
                        if scenario == "presetModel" { self.store.configuration.presets[0].modelOverride = "changed-model" }
                        if scenario == "rename" { self.store.configuration.presets[0].name += " (renamed)" }
                        if scenario == "switch" { pending?.model.selectPreset?(configuration.presets[1].id) }
                        if scenario == "directAfterKey" { pending?.model.selectPreset?(configuration.presets[3].id) }
                        pending?.updateConfiguration(self.store.configuration)
                        return "local-test-key"
                    }, sourceIsCurrent: { _ in scenario != "reselect" }, endObservation: { observationEnds += 1 },
                       start: { _, _, _ in starts += 1 })
                    defer { note.window?.close() }
                    let preserved: Bool
                    switch scenario {
                    case "manual": preserved = note.model.awaitingInput && note.model.draft == "manual draft"
                    case "manualSubmit": preserved = !note.model.awaitingInput && note.model.source == "manual draft"
                    case "rename", "switch":
                        preserved = note.model.source == "fixture" &&
                            note.model.preset.id == configuration.presets[scenario == "switch" ? 1 : 0].id
                    case "editBeforeKey", "editPreset", "deletePreset", "reasoning", "presetModel":
                        preserved = note.model.awaitingInput && note.model.draft == "fixture" &&
                            note.model.captureHint == .inputPresetChanged
                    case "directBeforeKey", "directAfterKey":
                        preserved = note.model.awaitingInput && note.model.draft == "fixture" &&
                            note.model.preset.id == configuration.presets[3].id && starts == 0
                        note.model.submit?()
                        checks[label + ".explicitSubmission"] = !note.model.awaitingInput && note.model.source == "fixture"
                    case "clipboard", "rotateKey": preserved = note.model.awaitingInput && note.model.draft == "fixture"
                    default: preserved = note.window?.isVisible == false
                    }
                    let expectedStarts = ["manualSubmit", "rename", "switch", "directBeforeKey", "directAfterKey"].contains(scenario) ? 1 : 0
                    let expectedReads = ["clipboard", "editBeforeKey", "directBeforeKey"].contains(scenario) ? 0 : 1
                    checks[label] = preserved && starts == expectedStarts && reads == expectedReads && observationEnds == 1
                } catch { checks[label] = false }
            }
            configuration.resultCache = .shared
            for mode in APIMode.allCases {
                configuration.apiMode = mode
                configuration.language = mode == .responses ? .simplifiedChinese : .english
                store.configuration = configuration
                var modeChecks: [String: Bool] = [:]
                var starts = 0
                let captured = " \u{FEFF}suc\u{200B}cess \r\n"
                guard let first = try? await prepareTriggeredSticky(configuration.presets[0], context: triggerContext,
                    selection: { .automatic(captured) }, readKey: { "local-test-key" },
                    readAutomaticKey: { await Task.yield(); return "local-test-key" },
                    sourceIsCurrent: { $0.utf8.elementsEqual(captured.utf8) }, start: { note, config, key in
                        starts += 1
                        note.model.start(configuration: config, key: key)
                    }) else { checks[mode.rawValue + ".captureStarted"] = false; continue }
                modeChecks["captureStarted"] = starts == 1 && first.model.source.utf8.elementsEqual(captured.utf8)
                modeChecks["captureTracksDestination"] = first.model.reading.sentTo ==
                    NoteDestination(configuration, credentialRevision: credentialRevision)
                let failure = createSticky(preset: .defaults[1], source: "unauthorized")
                let cancelled = createSticky(preset: .defaults[2], source: "cancel")
                let truncated = createSticky(preset: .defaults[2], source: "truncated")
                for sticky in [failure, cancelled, truncated] {
                    sticky.showWindow(nil)
                    sticky.model.start(configuration: configuration, key: "local-test-key")
                }
                let receivedFirst = await waitFor { !first.model.output.isEmpty }
                modeChecks["rendersBeforeCompletion"] = receivedFirst && first.model.running
                let receivedCancel = await waitFor { !cancelled.model.output.isEmpty }
                modeChecks["cancelReceivedPartial"] = receivedCancel
                cancelled.model.stop()
                let partial = cancelled.model.output
                let finished = await waitFor { !first.model.running && !failure.model.running && !truncated.model.running }
                modeChecks["streamsComplete"] = finished && first.model.state == .statusCompleted && first.model.output == "你好 🌍\n流式完成"
                modeChecks["apiFailureVisible"] = failure.model.displayedError == L10n.string(.apiKeyInvalid, language: configuration.language)
                modeChecks["truncatedStreamPreservesOutput"] = truncated.model.error != nil && truncated.model.output == "部分结果"
                try? await Task.sleep(for: .milliseconds(200))
                modeChecks["cancelStopsFurtherUpdates"] = cancelled.model.output == partial && cancelled.model.state == .statusStopped
                for note in [failure, cancelled, truncated] { note.window?.close() }
                first.model.retry?()
                let retried = await waitFor { !first.model.running }
                modeChecks["retryStartsFreshStream"] = retried && starts == 2 && first.model.output == "你好 🌍\n流式完成" && first.model.error == nil
                let parentOutput = first.model.output
                first.model.continueResult?(configuration.presets[3].id, false)
                let draft = stickies.values.first { $0.model.awaitingInput }
                modeChecks["assistantReceivesDraftOnly"] = draft?.model.draft == parentOutput && starts == 2
                draft?.window?.close()
                modeChecks["answerReadyForQuestion"] = await waitFor {
                    first.outputView?.isShowing(documentID: first.model.reading.revision) == true
                }
                if mode == .chatCompletions { credentialDidChange() }
                first.model.beginQuestion?()
                let asking = await waitFor { first.model.reading.asking }
                first.model.reading.context = .result
                first.model.reading.question = "fixture-question"
                if mode == .responses { credentialDidChange() }
                first.model.ask?()
                modeChecks["changedCredentialNeedsReview"] = starts == 2 && first.model.reading.asking &&
                    first.model.reading.question == "fixture-question" && first.model.reading.problem?.key == .inputServiceChanged &&
                    !stickies.values.contains { $0.model.reading.isFollowUp }
                first.model.ask?()
                let answer = stickies.values.first { $0.model.reading.isFollowUp }
                let answered = await waitFor { answer?.model.state == .statusCompleted }
                modeChecks["followUpUsesFreshNote"] = asking && answered && starts == 3 &&
                    first.model.source.utf8.elementsEqual(captured.utf8) && first.model.output == parentOutput
                if let answer, answered {
                    let original = answer.model.source
                    answer.model.reading.showSource = true
                    modeChecks["followUpAttachmentMatchesSelection"] = answer.model.reading.followUp?.attachments.map(\.text) == [parentOutput]
                    if mode == .responses {
                        // The first WebKit layout can precede the resized panel by a frame.
                        // Check the actual short answer, not an arbitrary window height.
                        let settled = await StickyPresetSwitchVerification.settledOutputLayout(answer, source: answer.model.output)
                        let view = answer.outputView
                        let fieldsVisible = answer.window.map { window in
                            [L10n.Key.followUpQuestion, .readingResultLabel].allSatisfy { key in
                                accessibilityElement(in: window, identifier: "reading." + key.rawValue) != nil
                            }
                        } == true
                        modeChecks["followUpSourceExpanded"] = settled && fieldsVisible && view.map {
                            $0.visibleRect.height + 1 >= $0.contentHeight &&
                            $0.contentHeight > 1 && $0.renderedText.contains("流式完成")
                        } == true
                        snapshot(answer.window, name: "follow-up-source.png")
                    }
                    answer.model.editInput?()
                    modeChecks["followUpEditsQuestionOnly"] = answer.model.draft == "fixture-question" && answer.model.awaitingInput
                    answer.model.draft = "unsent"
                    let questionID = answer.model.preset.id
                    answer.model.selectPreset?(configuration.presets[0].id)
                    let changed = answer.model.preset.id == configuration.presets[0].id
                    answer.model.selectPreset?(questionID)
                    modeChecks["draftCanReselectFollowUpWithoutTabs"] = changed && answer.model.preset.id == questionID &&
                        answer.model.reading.saved.isEmpty && answer.model.draft == "unsent" && starts == 3
                    answer.model.cancelEdit?()
                    modeChecks["cancelRestoresExactFollowUp"] = answer.model.source.utf8.elementsEqual(original.utf8) &&
                        answer.model.hasCompleteResult && starts == 3

                    @MainActor func branch(_ parent: StickyWindow?, question: String) async -> StickyWindow? {
                        guard let parent, await self.waitFor({
                            guard let view = parent.outputView else { return false }
                            return view.isShowing(documentID: parent.model.reading.revision) &&
                                view.renderedSource.utf8.elementsEqual(parent.model.output.utf8)
                        }) else { return nil }
                        let existing = Set(self.stickies.keys)
                        parent.model.beginQuestion?()
                        guard await self.waitFor({ parent.model.reading.asking || parent.model.reading.problem != nil }),
                              parent.model.reading.asking else { return nil }
                        // Use the composer's actual default, without overriding the inherited scope.
                        parent.model.reading.question = question
                        parent.model.ask?()
                        let added = self.stickies.filter { !existing.contains($0.key) }
                        guard !parent.model.reading.asking, added.count == 1, let note = added.values.first,
                              note.model.reading.followUp?.question == question,
                              await self.waitFor({ !note.model.running }), note.model.state == .statusCompleted,
                              note.model.output == "回答 \(question) 🌍\n流式完成" else { return nil }
                        return note
                    }
                    let left = await branch(answer, question: "fixture-A")
                    let right = await branch(answer, question: "fixture-B")
                    modeChecks["followUpSiblingsKeepRootMaterial"] = starts == 5 &&
                        left?.model.reading.followUp?.attachments.map(\.text) == [parentOutput] &&
                        right?.model.reading.followUp?.attachments.map(\.text) == [parentOutput] &&
                        answer.model.source.utf8.elementsEqual(original.utf8)
                    answer.window?.close()
                    let child = await branch(left, question: "fixture-A1")
                    modeChecks["followUpContinuesAfterParentCloses"] = starts == 6 &&
                        !stickies.values.contains { $0 === answer } &&
                        child?.model.reading.followUp?.attachments.map(\.text) == [parentOutput]
                    if let child, let right {
                        modeChecks.merge(await verifyConversation(child, sibling: right, mode: mode)) { $0 && $1 }
                    } else { modeChecks["branchTree"] = false }
                    for note in [left, right, child].compactMap({ $0 }) where stickies.values.contains(where: { $0 === note }) {
                        note.window?.close()
                    }
                } else { answer?.window?.close() }
                store.configuration.presets[1].modelOverride = "fixture-override"
                let startsBeforeProcessing = starts
                first.model.continueResult?(configuration.presets[1].id, false)
                let next = stickies.values.first { $0.model.awaitingInput && $0.model.draft == parentOutput }
                modeChecks["changedCredentialDraftsFullResult"] = next != nil && starts == startsBeforeProcessing
                next?.model.submit?()
                let processed = await waitFor { next?.model.state == .statusCompleted }
                modeChecks["processUsesPresetModel"] = processed && next?.model.reading.modelName == "fixture-override" &&
                    starts == startsBeforeProcessing + 1 && first.model.output == parentOutput
                next?.window?.close()
                let closing = createSticky(preset: .defaults[0], source: "cancel")
                closing.model.start(configuration: configuration, key: "local-test-key")
                _ = await waitFor { !closing.model.output.isEmpty }
                closing.window?.close()
                modeChecks["closeCancelsStream"] = !closing.model.running && closing.model.state == .statusStopped
                closeAll()
                modeChecks["allPanelsReleased"] = stickies.isEmpty
                for (name, passed) in modeChecks { checks[mode.rawValue + "." + name] = passed }
            }
            // Exercise a real AppKit quit while an isolated probe owns the gate.
            // Writing the report and exiting both require main-queue cleanup to run.
            let pending = createSticky(preset: configuration.presets[0], source: "", capturingSelection: true)
            var cancelled = false
            pending.cancelCapture = { cancelled = true }
            clipboardPhase(.began)
            NSApp.terminate(nil)
            await Task.yield()
            checks["capture.quitWaitsForClipboard"] = cancelled && quitAfterCopy && ClipboardAccessGate.shared.isBusy
            pending.window?.close()
            clipboardPhase(.ended)
            checks["capture.quitReleasesClipboard"] = !ClipboardAccessGate.shared.isBusy
            var report: [String: Any] = checks
            report["placement.frames"] = placementFrames
            report["passed"] = checks.values.allSatisfy { $0 }
            report["scope"] = "Synthetic selection and credential lookup, production note coordinator and loopback SSE for Responses and Chat Completions. No system selection, live API or Keychain."
            if let reportURL, let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: reportURL)
            }
            // The deferred quit is scheduled by clipboardPhase(.ended).
            if !quitAfterCopy { NSApp.terminate(nil) }
        }
    }

    /// Navigate by answer identity, then fork from a closed ancestor. An exact
    /// repeat should return the sibling's answer from local cache with no new POST.
    private func verifyConversation(_ child: StickyWindow, sibling: StickyWindow, mode: APIMode) async -> [String: Bool] {
        var checks: [String: Bool] = [:]
        guard let window = child.window, let otherWindow = sibling.window,
              let tree = child.model.conversation else { return ["branchTree": false] }
        func press(_ id: String) -> Bool {
            self.accessibilityElement(in: window, identifier: id)?.accessibilityPerformPress() == true
        }
        let rows = tree.rows(for: child.model)
        checks["branchLineage"] = rows.map(\.depth) == [0, 1, 2, 3, 2] &&
            rows.compactMap(\.question) == ["fixture-question", "fixture-A", "fixture-A1", "fixture-B"] &&
            rows.first(where: { $0.fork == 1 })?.open == false
        guard await waitFor({ self.accessibilityElement(in: window, identifier: "reading.branches") != nil }),
              press("reading.branches"),
              await waitFor({ self.accessibilityElement(in: window, identifier: "reading.fork.1") != nil }) else {
            checks["branchOutlineVisible"] = false
            return checks
        }
        checks["branchOutlineVisible"] = child.model.reading.showBranches
        let suffix = mode == .responses ? "" : "-en"
        _ = await StickyPresetSwitchVerification.settledOutputLayout(child, source: child.model.output)
        checks["branchTreeKeepsSiblingTitle"] = titleReachable(otherWindow.frame, behind: window.frame)
        snapshot(window, name: "conversation-tree\(suffix).png")
        let siblingID = sibling.model.reading.answerID
        // Moving an unpinned answer under the outline used to leave it hidden
        // even though AppKit reported keyboard focus on the requested answer.
        let original = otherWindow.frame
        let unpinned = accessibilityElement(in: otherWindow, identifier: "sticky.pin")?.accessibilityPerformPress() == true
        otherWindow.setFrameOrigin(window.frame.origin)
        window.makeKeyAndOrderFront(nil)
        checks["branchUnpinnedInitiallyCovered"] = await waitFor(attempts: 50) {
            unpinned && otherWindow.level == .normal && window.frame.intersects(otherWindow.frame) &&
                self.isAbove(otherWindow, window) == false
        }
        if press("reading.branch." + siblingID.uuidString) {
            checks["branchOpensSibling"] = await waitFor { sibling.window?.isKeyWindow == true }
            checks["branchRevealsUnpinnedSibling"] = await waitFor(attempts: 50) { self.isAbove(otherWindow, window) == true && !sibling.model.pinned }
        } else { checks["branchOpensSibling"] = false }
        window.makeKeyAndOrderFront(nil)
        checks["branchRespectsUnpinAfterFocus"] = otherWindow.level == .normal && !sibling.model.pinned
        if press("reading.fork." + siblingID.uuidString), sibling.model.reading.asking {
            checks["branchRevealsUnpinnedComposer"] = await waitFor(attempts: 50) { self.isAbove(otherWindow, window) == true && !sibling.model.pinned }
            sibling.model.reading.question = "Only the right branch"
            let other = try? sibling.model.nextQuestion()
            checks["forkFromSibling"] = other?.history.map(\.question) == ["fixture-question", "fixture-B"] &&
                !child.model.reading.asking
            window.makeKeyAndOrderFront(nil)
            checks["branchProtectsOpenDraft"] = await waitFor {
                self.accessibilityElement(in: window, identifier: "reading.fork." + siblingID.uuidString) == nil
            }
            sibling.model.escape?()
            checks["branchRestoresActionAfterCancel"] = await waitFor {
                self.accessibilityElement(in: window, identifier: "reading.fork." + siblingID.uuidString) != nil
            }
        } else { checks["forkFromSibling"] = false }
        window.makeKeyAndOrderFront(nil)
        otherWindow.setFrameOrigin(original.origin)
        checks["branchRepinAfterNavigation"] = accessibilityElement(in: otherWindow, identifier: "sticky.pin")?
            .accessibilityPerformPress() == true && otherWindow.level == .floating && sibling.model.pinned
        guard press("reading.fork.1"), await waitFor({ child.model.reading.asking }) else {
            checks["forkFromClosedAncestor"] = false
            return checks
        }
        let previous = child.model.output
        let ids = Set(stickies.keys)
        let oversized = String(repeating: "x", count: NoteInput.maximumInputBytes)
        child.model.reading.question = oversized
        child.model.ask?()
        checks["branchLimitPreservesDraft"] = child.model.reading.problem?.key == .followUpTooLarge &&
            child.model.reading.question == oversized && child.model.reading.asking &&
            child.model.output == previous && Set(stickies.keys) == ids
        child.model.reading.dismissProblem()
        let repeatedQuestion = " \u{FEFF}fixture-\u{200B}B \n"
        child.model.reading.question = repeatedQuestion
        let projected = try? child.model.nextQuestion()
        checks["forkFromClosedAncestor"] = child.model.reading.context == .branch(1) &&
            projected?.messages == sibling.model.reading.followUp?.messages &&
            projected?.history.count == 1 && projected?.attachments == sibling.model.reading.followUp?.attachments
        if await waitFor({ self.accessibilityElement(in: window, identifier: "reading.contextPreview") != nil }) {
            _ = press("reading.contextPreview")
        }
        checks["branchContextPreview"] = await waitFor {
            self.accessibilityElement(in: window, identifier: "reading." + L10n.Key.followUpAnswer.rawValue) != nil &&
                self.accessibilityElement(in: window, identifier: "reading.historyQuestion.2") == nil
        }
        let settled = await StickyPresetSwitchVerification.settledOutputLayout(child, source: child.model.output)
        checks["branchPreviewFitsPanel"] = settled && window.frame.height <= StickyWindow.maximumHeight &&
            window.contentView.map { $0.bounds.height <= StickyWindow.maximumHeight } == true
        checks["branchPreviewKeepsSiblingTitle"] = titleReachable(otherWindow.frame, behind: window.frame)
        let previewHeight = window.frame.height
        snapshot(window, name: "conversation-fork\(suffix).png")

        let hits = ModelCache.shared.statistics.localHits
        let completed = ModelCache.shared.statistics.completedRequests
        child.model.ask?()
        let opened = stickies.filter { !ids.contains($0.key) }
        let repeated = opened.values.first
        checks["branchCacheReusesMatchingPath"] = opened.count == 1 && repeated?.model.state == .statusCached &&
            repeated?.model.output == sibling.model.output && previous == child.model.output &&
            repeated?.model.reading.followUp?.question.utf8.elementsEqual(repeatedQuestion.utf8) == true &&
            repeated?.model.reading.ancestors == sibling.model.reading.ancestors &&
            ModelCache.shared.statistics.localHits == hits + 1 &&
            ModelCache.shared.statistics.completedRequests == completed
        repeated?.window?.close()
        let collapsed = await StickyPresetSwitchVerification.settledOutputLayout(child, source: previous)
        checks["branchCollapseKeepsSiblingTitle"] = collapsed && window.frame.height < previewHeight &&
            titleReachable(otherWindow.frame, behind: window.frame)

        // A selection in the third answer is a new scope. Neither the original
        // material nor the siblings may be attached or appear in the new outline.
        if let view = child.outputView, await waitFor({ view.isShowing(documentID: child.model.reading.revision) }) {
            // A range around the Markdown root has endpoints outside the text index.
            let unmapped = """
                (() => {
                    const selection = window.getSelection(), range = document.createRange();
                    range.selectNode(document.getElementById('markdown-root'));
                    selection.removeAllRanges();
                    selection.addRange(range);
                    return !selection.isCollapsed && window.sticky.selection().text === '';
                })()
                """
            for (name, script) in [("blank", "window.sticky.selectRange(2, 1).text === ' '"), ("unmapped", unmapped)] {
                let selected = try? await view.evaluate(script) as? Bool
                child.model.beginQuestion?()
                let rejected = await waitFor { child.model.reading.asking || child.model.reading.problem != nil }
                checks[name + "SelectionNeverWidensToBranch"] = selected == true && rejected &&
                    !child.model.reading.asking && child.model.reading.problem?.key == .selectionNoteEmpty
                child.model.reading.cancelQuestion()
            }
            _ = try? await view.evaluate("window.sticky.selectRange(0, 2)")
            child.model.beginQuestion?()
            let asking = await waitFor { child.model.reading.asking || child.model.reading.problem != nil }
            checks["branchSelectionDefaultsToNarrowScope"] = asking && child.model.reading.context == .selection &&
                child.model.reading.selection == "回答"
            child.model.reading.question = "fixture-narrow"
            child.model.ask?()
            if let narrow = stickies.first(where: { !ids.contains($0.key) })?.value {
                let complete = await waitFor { narrow.model.hasCompleteResult }
                let path = narrow.model.reading.followUp
                let outline = narrow.model.conversation?.rows(for: narrow.model)
                checks["branchSelectionStartsNewRoot"] = complete && path?.history.isEmpty == true &&
                    path?.attachments.map(\.text) == ["回答"] && path?.messages.count == 1 &&
                    outline?.map(\.depth) == [0, 1] && outline?.compactMap(\.question) == ["fixture-narrow"] &&
                    outline?.first?.id != child.model.reading.answerID
                narrow.window?.close()
            } else { checks["branchSelectionStartsNewRoot"] = false }
        } else { checks["branchSelectionDefaultsToNarrowScope"] = false }

        // A different service selected before the composer opens must not receive old material.
        let current = store.configuration
        defer { store.configuration = current }
        store.configuration.model = "review-before-sending"
        child.model.forkQuestion?(1)
        child.model.reading.question = "keep draft"
        child.model.ask?()
        checks["branchDestinationReviewedBeforeSending"] = child.model.reading.problem?.key == .inputServiceChanged &&
            child.model.reading.asking && child.model.reading.question == "keep draft" && Set(stickies.keys) == ids
        child.model.escape?()
        child.model.retry?()
        checks["branchRetryReviewKeepsAnswer"] = child.model.reading.problem?.key == .inputServiceChanged &&
            child.model.output == previous && child.model.hasCompleteResult
        child.model.reading.dismissProblem()
        child.model.editInput?()
        child.model.draft = "edited on previous service"
        child.model.submit?()
        checks["branchEditReviewKeepsDraft"] = child.model.error?.key == .inputServiceChanged &&
            child.model.awaitingInput && child.model.draft == "edited on previous service"
        child.model.cancelEdit?()

        // A saved non-question tab must never supply an assistant answer.
        let id = child.model.reading.answerID
        let questionID = child.model.preset.id
        let alternate = NoteReading.Result(preset: current.presets[0], model: current.model, output: "alternate",
                                           state: .statusCompleted, following: true, position: nil)
        child.model.showSaved(alternate, position: nil)
        child.model.forkQuestion?(1)
        checks["branchExcludesOtherPreset"] = child.model.activeQuestion == nil && !child.model.reading.asking &&
            child.model.reading.answerID != id
        child.model.openResult?(questionID)
        checks["branchRestoredWithSavedAnswer"] = child.model.activeQuestion?.question == "fixture-A1" &&
            child.model.reading.answerID == id && child.model.output == previous &&
            child.model.reading.sentTo?.model == current.model && tree.rows(for: child.model).map(\.id) == rows.map(\.id)
        child.model.reading.showBranches = true
        child.model.editInput?()
        child.model.draft = "discard this edit"
        child.model.escape?()
        checks["branchEscapeCancelsEdit"] = !child.model.awaitingInput && child.model.output == previous &&
            child.model.reading.answerID == id && child.model.reading.showBranches

        // A is now represented only by A1's history. It must not move behind B.
        let path = child.model.reading.ancestors.map(\.id)
        guard let parentID = path.last,
              let parent = stickies.values.first(where: { $0.model.reading.answerID == parentID }) else {
            checks["branchParentFound"] = false
            return checks
        }
        parent.window?.close()
        let remaining = tree.rows(for: child.model)
        checks["branchSiblingOrderAfterClose"] = remaining.map(\.id) == rows.map(\.id) &&
            remaining.filter { $0.depth == 2 }.compactMap(\.question) == ["fixture-A", "fixture-B"]
        checks["branchPathAfterClose"] = remaining.first(where: { $0.id == parentID })?.open == false &&
            remaining.filter { $0.fork != nil }.map(\.id) == path + [id] &&
            child.model.activeQuestion?.history.map(\.question) == ["fixture-question", "fixture-A"]
        return checks
    }

    private func waitFor(attempts: Int = 500, _ condition: () -> Bool) async -> Bool {
        for _ in 0..<attempts {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}
