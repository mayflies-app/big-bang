import AppKit
import BigBangCore
import BigBangSelection

/// A request identifies the saved action. Only the event that actually held
/// a key can supply a release signal for clipboard fallback.
struct PresetInvocation {
    struct KeyRelease {
        let code: UInt16?
        let wait: @MainActor () async -> Bool
    }

    let id: UUID
    var keyRelease: KeyRelease?
    var searchFocus: SearchFocus?

    func resolve(in presets: [Preset]) -> Preset? {
        presets.first { $0.id == id }
    }

    @MainActor func capture(using reader: SelectionReader, copyFallback: Bool, workspacePID: Int32,
                            clipboardPhase: @escaping @MainActor (SelectionClipboardPhase) -> Void) async throws -> SelectionCapture {
        try await reader.capture(copyFallback: copyFallback, triggerKeyCode: keyRelease?.code,
                                 expectedWorkspacePID: workspacePID,
                                 waitForKeyRelease: { _ = await keyRelease?.wait() },
                                 onClipboardPhase: clipboardPhase)
    }
}

@MainActor final class PresetMenu: NSObject {
    var onInvoke: ((PresetInvocation) -> Void)?

    func append(_ presets: [Preset], to menu: NSMenu) {
        menu.addItem(withTitle: L10n.string(presets.isEmpty ? .presetEmpty : .menuPresets), action: nil, keyEquivalent: "")
        for preset in PresetChoice.choices(presets) {
            let item = menu.addItem(withTitle: preset.title,
                                    action: #selector(invoke(_:)), keyEquivalent: "")
            item.representedObject = preset.id
            item.target = self
        }
    }

    @objc private func invoke(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID else { return }
        onInvoke?(PresetInvocation(id: id))
    }
}

/// The picker never becomes the active application. Capture starts only after
/// dismissal so its search field cannot supply the text for a preset.
@MainActor final class PresetSearchPanel: NSPanel, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    override var canBecomeKey: Bool { true }
    private let field = NSSearchField()
    private let table = NSTableView()
    private let empty = NSTextField(labelWithString: "")
    private var presets: [PresetChoice] = []
    private var matches: [PresetChoice] = []
    private(set) var presentationID = UUID()
    private var invoke: ((UUID) -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 270),
                   styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        field.frame = NSRect(x: 12, y: 228, width: 336, height: 28)
        field.controlSize = .large
        field.delegate = self
        field.setAccessibilityIdentifier("presetSearch.query")
        let scroll = NSScrollView(frame: NSRect(x: 8, y: 10, width: 344, height: 208))
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        table.headerView = nil
        table.rowHeight = 28
        table.backgroundColor = .clear
        table.style = .inset
        let column = NSTableColumn(identifier: .init("preset"))
        column.width = 300
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clickedRow)
        table.setAccessibilityIdentifier("presetSearch.results")
        scroll.documentView = table
        contentView?.addSubview(scroll)
        contentView?.addSubview(field)
        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        empty.setAccessibilityIdentifier("presetSearch.empty")
        empty.frame = NSRect(x: 12, y: 120, width: 336, height: 24)
        contentView?.addSubview(empty)
    }

    func present(_ presets: [Preset], invoke: @escaping (UUID) -> Void) {
        presentationID = UUID()
        self.presets = PresetChoice.choices(presets)
        self.invoke = invoke
        title = L10n.string(.presetSearch)
        field.placeholderString = title
        field.setAccessibilityLabel(title)
        table.setAccessibilityLabel(L10n.string(.menuPresets))
        empty.stringValue = L10n.string(.presetSearchEmpty)
        field.stringValue = ""
        center()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(field)
        filter()
    }

    override func resignKey() {
        super.resignKey()
        guard invoke != nil else { return }
        // Losing focus can itself be part of orderOut. Retire the callback now,
        // then hide without re-entering AppKit's focus transition.
        invoke = nil
        let retired = presentationID
        DispatchQueue.main.async { [weak self] in
            guard let self, self.presentationID == retired else { return }
            self.dismiss()
        }
    }

    func dismiss() {
        invoke = nil
        _ = field.abortEditing()
        if isVisible { orderOut(nil) }
        field.stringValue = ""
        presets.removeAll()
        matches.removeAll()
        table.reloadData()
    }

    override func sendEvent(_ event: NSEvent) {
        // A mouse press can end field editing before the table sends its action.
        // Never let a click during IME composition submit a highlighted candidate.
        if event.type == .leftMouseDown, (field.currentEditor() as? NSTextView)?.hasMarkedText() == true,
           table.visibleRect.contains(table.convert(event.locationInWindow, from: nil)) { return }
        if event.type == .keyDown, firstResponder === table {
            switch event.keyCode {
            case 36, 76: choose(row: table.selectedRow); return
            case 53: dismiss(); return
            default: break
            }
        }
        super.sendEvent(event)
    }

    @objc private func clickedRow() { choose(row: table.clickedRow) }

    private func choose(row: Int) {
        guard isKeyWindow, isVisible, (field.currentEditor() as? NSTextView)?.hasMarkedText() != true,
              matches.indices.contains(row), let invoke else { return }
        let id = matches[row].id
        dismiss()
        invoke(id)
    }

    private func filter() {
        let query = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        matches = presets.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
        empty.isHidden = !matches.isEmpty
        table.reloadData()
        table.layoutSubtreeIfNeeded()
        if matches.isEmpty { table.deselectAll(nil) }
        else { select(0) }
    }

    private func select(_ row: Int) {
        guard matches.indices.contains(row) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func page(_ direction: Int) {
        guard !matches.isEmpty else { return }
        let height = max(1, table.rowHeight + table.intercellSpacing.height)
        let rows = max(1, Int(table.visibleRect.height / height))
        select(min(matches.count - 1, max(0, table.selectedRow + direction * rows)))
    }

    func controlTextDidChange(_ obj: Notification) { filter() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard !textView.hasMarkedText() else { return false }
        switch command {
        case #selector(NSResponder.moveUp(_:)): select(table.selectedRow - 1)
        case #selector(NSResponder.moveDown(_:)): select(table.selectedRow + 1)
        case #selector(NSResponder.pageUp(_:)), #selector(NSResponder.scrollPageUp(_:)): page(-1)
        case #selector(NSResponder.pageDown(_:)), #selector(NSResponder.scrollPageDown(_:)): page(1)
        case #selector(NSResponder.insertNewline(_:)): choose(row: table.selectedRow)
        case #selector(NSResponder.cancelOperation(_:)): dismiss()
        default: return false
        }
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { matches.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard matches.indices.contains(row) else { return nil }
        let cell = tableView.makeView(withIdentifier: SearchRow.reuseID, owner: nil) as? SearchRow ?? SearchRow(frame: .zero)
        cell.display(matches[row])
        cell.showReturnKey(tableView.selectedRow == row)
        return cell
    }

    // Selection is secondary while the field owns focus. Keep the Return
    // target identifiable even without the system's selection tint.
    func tableViewSelectionDidChange(_ notification: Notification) {
        table.enumerateAvailableRowViews { [table] view, row in
            (view.view(atColumn: 0) as? SearchRow)?.showReturnKey(table.selectedRow == row)
        }
    }
}

/// Keep the ordinal, the end of a long name and the shortcut independently legible.
@MainActor private final class SearchRow: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("presetSearch.row")
    private let name = NSTextField(labelWithString: "")
    private let shortcut = NSTextField(labelWithString: "")
    private let returnKey = NSImageView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseID
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        returnKey.image = NSImage(systemSymbolName: "return", accessibilityDescription: nil)
        returnKey.contentTintColor = .controlAccentColor
        returnKey.translatesAutoresizingMaskIntoConstraints = false
        returnKey.setAccessibilityElement(false)
        addSubview(returnKey)
        for label in [name, shortcut] {
            label.translatesAutoresizingMaskIntoConstraints = false
            label.maximumNumberOfLines = 1
            label.setAccessibilityElement(false)
            addSubview(label)
        }
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        shortcut.textColor = .secondaryLabelColor
        shortcut.alignment = .right
        shortcut.setContentHuggingPriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            returnKey.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            returnKey.widthAnchor.constraint(equalToConstant: 15),
            returnKey.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.leadingAnchor.constraint(equalTo: returnKey.trailingAnchor, constant: 5),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.trailingAnchor.constraint(equalTo: shortcut.leadingAnchor, constant: -8),
            shortcut.centerYAnchor.constraint(equalTo: centerYAnchor),
            shortcut.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            shortcut.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.4)
        ])
    }
    required init?(coder: NSCoder) { return nil }

    func showReturnKey(_ show: Bool) {
        returnKey.isHidden = !show
        setAccessibilitySelected(show)
    }

    func display(_ item: PresetChoice) {
        name.stringValue = item.displayName
        shortcut.stringValue = item.shortcut
        toolTip = item.title
        setAccessibilityLabel(item.title)
        setAccessibilityIdentifier("presetSearch.result.\(item.id)")
    }
}

/// Number otherwise indistinguishable entries in saved order, before filtering.
/// Never expose a user prompt to disambiguate a name in a public menu.
struct PresetChoice: Identifiable {
    let id: UUID
    let name: String
    let displayName: String
    let shortcut: String
    var title: String { shortcut.isEmpty ? displayName : displayName + "    " + shortcut }

    static func choices(_ presets: [Preset], showShortcuts: Bool = true, language: AppLanguage = L10n.currentLanguage) -> [Self] {
        let counts = Dictionary(grouping: presets, by: \.name).mapValues(\.count)
        var positions: [String: Int] = [:]
        return presets.map { preset in
            let name = preset.name
            positions[name, default: 0] += 1
            let prefix = counts[name] == 1 ? "" : "\(positions[name, default: 0]) · "
            let shortcut = showShortcuts && preset.shortcut != .unbound ? preset.shortcut.displayLabel(language: language) : ""
            return Self(id: preset.id, name: name, displayName: prefix + name, shortcut: shortcut)
        }
    }
}

extension PresetSearchPanel {
    func submitFixtureSearch(_ text: String) {
        guard let editor = field.currentEditor() as? NSTextView else { return }
        editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    }

    /// Offline fixture for the same native field, list and responder commands used by the picker.
    func verifySearch(capture: ((NSWindow) -> Void)? = nil) -> [String: Bool] {
        var checks: [String: Bool] = [:]
        var received: [UUID] = []
        let presets = ["Other", "Test 甲", "Test 乙"].map { Preset(name: $0, prompt: "Test", shortcut: .unbound) }
        func indicated(_ row: Int) -> Bool {
            guard let view = table.view(atColumn: 0, row: row, makeIfNecessary: true) else { return false }
            return view.subviews.contains { $0 is NSImageView && !$0.isHidden }
        }
        present(presets) { received.append($0) }
        defer { dismiss() }
        guard let editor = field.currentEditor() as? NSTextView else { return ["searchHasEditor": false] }
        checks["searchHasEditor"] = isKeyWindow && styleMask.contains(.nonactivatingPanel)
        func command(_ action: Selector) { _ = control(field, textView: editor, doCommandBy: action) }
        func type(_ text: String) {
            field.stringValue = text
            controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        type("no matching preset")
        command(#selector(NSResponder.insertNewline(_:)))
        checks["searchEmptyDoesNotInvoke"] = !empty.isHidden && received.isEmpty && isVisible
        type("test")
        let indicatedFirst = indicated(0) && !indicated(1)
        command(#selector(NSResponder.moveDown(_:)))
        checks["searchReturnIndicatorTracksSelection"] = indicatedFirst && !indicated(0) && indicated(1)
        command(#selector(NSResponder.insertNewline(_:)))
        checks["searchFilteredKeyboardSelection"] = received == [presets[2].id] && !isVisible
        present(presets) { received.append($0) }
        command(#selector(NSResponder.cancelOperation(_:)))
        checks["searchCancelDoesNotInvoke"] = received.count == 1 && !isVisible

        let longName = String(repeating: "Repeated ", count: 8) + "中文 🌍"
        let shortcut = Preset.defaults[0].shortcut
        let many = (0..<32).map { Preset(name: longName, prompt: "Private", shortcut: $0 == 0 ? shortcut : .unbound) }
        let firstPresentation = presentationID
        present(many) { received.append($0) }
        checks["searchReopensAtFirstMatch"] = presentationID != firstPresentation && field.stringValue.isEmpty &&
            table.selectedRow == 0 && table.numberOfRows == many.count
        checks["searchDuplicateNamesStayDistinct"] = Set(matches.map(\.title)).count == many.count &&
            !matches.contains(where: { $0.title.contains("Private") })
        let first = table.view(atColumn: 0, row: 0, makeIfNecessary: true)
        first?.layoutSubtreeIfNeeded()
        let labels = first?.subviews.compactMap { $0 as? NSTextField } ?? []
        let name = labels.first { $0.stringValue.hasPrefix("1 · Repeated") }
        let key = labels.first { $0.stringValue == shortcut.label }
        checks["searchLongNameKeepsShortcutVisible"] = name.map { title in
            guard let key, let first else { return false }
            return title.frame.width > 0 && title.frame.maxX < key.frame.minX &&
                key.frame.width + 1 >= key.intrinsicContentSize.width && key.frame.maxX <= first.bounds.maxX + 1 &&
                first.toolTip == matches.first?.title && first.accessibilityLabel() == matches.first?.title
        } ?? false
        guard let nextEditor = field.currentEditor() as? NSTextView else {
            checks["searchReopenedEditor"] = false
            return checks
        }
        nextEditor.setMarkedText("候选", selectedRange: NSRange(location: 2, length: 0),
                                 replacementRange: NSRange(location: NSNotFound, length: 0))
        let handled = control(field, textView: nextEditor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        let paged = control(field, textView: nextEditor, doCommandBy: #selector(NSResponder.pageDown(_:)))
        choose(row: 0)
        checks["searchCompositionDoesNotInvoke"] = nextEditor.hasMarkedText() && !handled && !paged && received.count == 1 && isVisible
        nextEditor.unmarkText()
        type("repeated")
        let down = control(field, textView: nextEditor, doCommandBy: #selector(NSResponder.pageDown(_:)))
        let destination = table.selectedRow
        let visible = destination > 1 && table.visibleRect.intersects(table.rect(ofRow: destination))
        let up = control(field, textView: nextEditor, doCommandBy: #selector(NSResponder.scrollPageUp(_:)))
        checks["searchPageMovesSelectionAndKeepsEditor"] = down && visible && up && table.selectedRow == 0 &&
            field.currentEditor() === nextEditor && received.count == 1
        select(many.count - 1)
        checks["searchLastRowVisible"] = table.selectedRow == many.count - 1 &&
            table.visibleRect.intersects(table.rect(ofRow: many.count - 1))
        choose(row: -1)
        checks["searchBlankClickDoesNotInvoke"] = received.count == 1 && isVisible
        choose(row: 3)
        checks["searchClickUsesClickedID"] = received.last == many[3].id && received.count == 2 && !isVisible
        present(many) { received.append($0) }
        checks["searchReopenResetsScroll"] = table.selectedRow == 0 && table.visibleRect.intersects(table.rect(ofRow: 0))
        orderOut(nil)
        choose(row: 1)
        checks["searchLostFocusDropsCallback"] = invoke == nil && received.count == 2
        present(many) { received.append($0) }
        func tableKey(_ key: UInt16, _ characters: String) {
            guard makeFirstResponder(table), let event = NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: key) else { return }
            sendEvent(event)
        }
        select(2)
        tableKey(36, "\r")
        checks["searchTableEnterUsesSelection"] = received.last == many[2].id && received.count == 3 && !isVisible
        present(many) { received.append($0) }
        tableKey(53, "\u{1b}")
        checks["searchTableEscapeCancels"] = received.count == 3 && !isVisible
        if let capture {
            present(Preset.defaults + Array(many[1...3])) { _ in }
            contentView?.layoutSubtreeIfNeeded()
            capture(self)
        }
        return checks
    }
}
