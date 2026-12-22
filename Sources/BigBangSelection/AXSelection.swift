import ApplicationServices
import Foundation

/// Decode a single AX attribute batch and retain only the evidence needed
/// to revalidate that selection before copying or sending it to a model.
enum AXSelection {
    private static let rangeAttributes = [kAXSelectedTextRangeAttribute, kAXSelectedTextRangesAttribute]
    static let attributes = rangeAttributes + [kAXSelectedTextAttribute, kAXDOMClassListAttribute,
                                               kAXSelectedTextMarkerRangeAttribute]
    private static let limit = SelectionCapture.maximumInputBytes
    typealias Lookup = (String, CFTypeRef) -> CFTypeRef?

    // A failed range or DOM query cannot prove that the primary selection
    // is complete or that a web marker belongs to the focused editor.
    private static func reliable(_ batch: AXAttributeBatch) -> Bool {
        if let classes = batch.values[kAXDOMClassListAttribute], !(classes is [String]) { return false }
        return !rangeAttributes.contains(where: batch.failed) && !batch.failed(kAXDOMClassListAttribute)
    }

    static func decode(_ batch: AXAttributeBatch, identity: AXFocusIdentity,
                       parameterized: Lookup) -> (AccessibilitySelection, Evidence) {
        guard identity.state == .ordinary else { return (.init(focusState: identity.state), .unavailable) }
        guard reliable(batch) else {
            return (.init(content: identity.requiresMarker ? .unavailable : .copy(editor: true)), .unavailable)
        }
        var values = batch.values
        values[kAXRoleAttribute] = identity.role as NSString?
        return decode(values, requiresMarker: identity.requiresMarker, parameterized: parameterized)
    }

    struct MarkerRead {
        let text: String?
        let length: Int?
    }

    enum Evidence: @unchecked Sendable {
        case unavailable
        case ranges([NSRange], String?)
        case text(String, [NSRange], AXTextMarkerRange?)
        case marker(AXTextMarkerRange, [NSRange], MarkerRead, webArea: Bool)

        var requiredAttributes: [String] {
            switch self {
            case .unavailable: return []
            case .text(_, _, let marker):
                return rangeAttributes + [kAXSelectedTextAttribute] + (marker == nil ? [] : [kAXSelectedTextMarkerRangeAttribute])
            case .marker(_, _, _, let webArea):
                return rangeAttributes + [kAXSelectedTextMarkerRangeAttribute, kAXDOMClassListAttribute]
                    + (webArea ? [kAXSelectedTextAttribute] : [])
            case .ranges(let ranges, _):
                return ranges.count > 1 ? rangeAttributes + [kAXSelectedTextAttribute] : rangeAttributes
            }
        }

        func matches(_ batch: AXAttributeBatch, parameterized: Lookup = { _, _ in nil }) -> Bool {
            reliable(batch) && matches(batch.values, parameterized: parameterized)
        }

        func matches(_ values: [String: AnyObject], parameterized: Lookup = { _, _ in nil }) -> Bool {
            switch self {
            case .unavailable: return true
            case .text(let text, let ranges, let marker):
                if let marker {
                    guard let current = selectedMarker(values), CFEqual(marker, current) else { return false }
                }
                guard let current = values[kAXSelectedTextAttribute] as? String else { return false }
                return current.utf8.elementsEqual(text.utf8) && AXSelection.ranges(values) == ranges
            case .ranges(let expected, let text):
                guard AXSelection.ranges(values) == expected else { return false }
                guard let text else { return true }
                let current = rangeText(expected, selected: values[kAXSelectedTextAttribute] as? String,
                                        parameterized: parameterized)
                return current?.utf8.elementsEqual(text.utf8) == true
            case .marker(let expected, let ranges, let read, let webArea):
                guard AXSelection.ranges(values) == ranges,
                      !isEditorInput(classes: values[kAXDOMClassListAttribute] as? [String] ?? []),
                      let marker = selectedMarker(values), CFEqual(expected, marker) else { return false }
                guard let text = read.text else { return true }
                let current = markerSelection(marker, ranges: ranges, webArea: webArea,
                                              selected: values[kAXSelectedTextAttribute] as? String, parameterized: parameterized)
                return current.length == read.length && current.text?.utf8.elementsEqual(text.utf8) == true
            }
        }
    }

    /// An empty list means the source offers no ordinary range. A malformed
    /// multi-range response cannot safely be replaced with its primary range.
    private static func ranges(_ values: [String: AnyObject]) -> [NSRange]? {
        func decode(_ raw: AnyObject) -> NSRange? {
            guard CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
            let value = unsafeBitCast(raw, to: AXValue.self)
            var range = CFRange()
            guard AXValueGetType(value) == .cfRange, AXValueGetValue(value, .cfRange, &range),
                  range.location >= 0, range.location != NSNotFound, range.length >= 0,
                  range.length <= Int.max - range.location else { return nil }
            return NSRange(location: range.location, length: range.length)
        }
        if let raw = values[kAXSelectedTextRangesAttribute], !(raw is NSArray) { return nil }
        if let all = values[kAXSelectedTextRangesAttribute] as? NSArray, all.count > 0 {
            guard all.count <= 64 else { return nil }
            let decoded = all.compactMap { decode($0 as AnyObject) }.sorted { $0.location < $1.location }
            guard decoded.count == all.count else { return nil }
            for (lhs, rhs) in zip(decoded, decoded.dropFirst()) where lhs.upperBound > rhs.location { return nil }
            return decoded
        }
        guard let raw = values[kAXSelectedTextRangeAttribute] else { return [] }
        return decode(raw).map { [$0] }
    }

    // AX ranges count UTF-16 code units, whereas the request limit counts UTF-8 bytes.
    private static func complete(_ text: String?, length: Int?) -> String? {
        guard let text, !text.isEmpty, length == nil || length == text.utf16.count else { return nil }
        return text
    }

    private static func selectedMarker(_ values: [String: AnyObject]) -> AXTextMarkerRange? {
        guard let marker = values[kAXSelectedTextMarkerRangeAttribute],
              CFGetTypeID(marker) == AXTextMarkerRangeGetTypeID() else { return nil }
        return unsafeBitCast(marker, to: AXTextMarkerRange.self)
    }

    private static func markerSelection(_ marker: AXTextMarkerRange, ranges: [NSRange], webArea: Bool,
                                        selected: String?, parameterized: Lookup) -> MarkerRead {
        let ordinary = ranges.first?.length
        let length = (parameterized(kAXLengthForTextMarkerRangeParameterizedAttribute, marker) as? NSNumber)?.intValue
        let missing = MarkerRead(text: nil, length: length)
        if let length {
            guard length > 0, length <= limit, ordinary == nil || ordinary == 0 || ordinary == length else { return missing }
        }
        // A web area can expose a zero-length ordinary range for a real document selection.
        let expected = length ?? (ordinary == 0 ? nil : ordinary)
        let plain = parameterized(kAXStringForTextMarkerRangeParameterizedAttribute, marker) as? String
        var text = complete(plain, length: expected)
        if text == nil {
            let attributed = parameterized(kAXAttributedStringForTextMarkerRangeParameterizedAttribute, marker) as? NSAttributedString
            // WebKit's marker length can omit generated content in the rendered
            // selection. Verify the two renderings of the same nonempty range
            // without guessing which characters the browser generated.
            if webArea, let length, let plain, plain.utf16.count > length {
                guard (ordinary ?? 0) == 0, plain.utf8.count <= limit,
                      !CFEqual(AXTextMarkerRangeCopyStartMarker(marker), AXTextMarkerRangeCopyEndMarker(marker)),
                      attributed?.string.utf8.elementsEqual(plain.utf8) == true else { return missing }
                text = plain
            } else {
                text = complete(attributed?.string, length: expected)
            }
        }
        // A document may expose both APIs. Never choose between two different
        // nonempty selections, even if their positions and lengths agree.
        if webArea, let text, let selected, !selected.isEmpty, !selected.utf8.elementsEqual(text.utf8) {
            return missing
        }
        return MarkerRead(text: text, length: length)
    }

    private static func rangeText(_ ranges: [NSRange], selected: String?, parameterized: Lookup) -> String? {
        var pieces: [String] = []
        var total = 0
        for range in ranges where range.length > 0 {
            var cfRange = CFRange(location: range.location, length: range.length)
            guard let value = AXValueCreate(.cfRange, &cfRange),
                  let text = complete(parameterized(kAXStringForRangeParameterizedAttribute, value) as? String, length: range.length)
                    ?? complete((parameterized(kAXAttributedStringForRangeParameterizedAttribute, value) as? NSAttributedString)?.string,
                                length: range.length) else { return nil }
            total += text.utf8.count
            pieces.append(text)
            if total > limit { break }
        }
        // Some controls return only the primary selection in AXSelectedText.
        // Preserve native separators only after verifying every piece in document order.
        if pieces.count > 1, let selected, selected.utf8.count <= limit {
            for separator in ["\n", "\r\n", "\r", "\u{2028}", "\u{2029}", ""] {
                guard selected.utf8.count == total + separator.utf8.count * (pieces.count - 1) else { continue }
                if selected.utf8.elementsEqual(pieces.joined(separator: separator).utf8) { return selected }
            }
        }
        return pieces.joined(separator: "\n")
    }

    static func decode(_ values: [String: AnyObject], requiresMarker: Bool = false,
                       parameterized: Lookup) -> (AccessibilitySelection, Evidence) {
        let editor = isEditorInput(classes: values[kAXDOMClassListAttribute] as? [String] ?? [])
        // A missing proof is not a focus change. Keep the note usable, but never
        // authorize Copy or return speculative text from a conflicting focus.
        let fallback = AccessibilitySelection(content: requiresMarker ? .unavailable : .copy(editor: editor))
        guard let ranges = ranges(values) else { return (fallback, .unavailable) }
        let evidence: Evidence = ranges.isEmpty ? .unavailable : .ranges(ranges, nil)
        let length = ranges.reduce(0) { min(limit + 1, $0 + min($1.length, limit + 1)) }
        guard length <= limit else { return (.init(content: .tooLarge), evidence) }

        let role = values[kAXRoleAttribute] as? String
        let selected = values[kAXSelectedTextAttribute] as? String
        if !requiresMarker {
            if ranges.count <= 1, let text = complete(selected, length: ranges.first?.length) {
                // A marker can be the only way to distinguish identical text at two offsets.
                let marker = ranges.isEmpty && !editor ? selectedMarker(values) : nil
                return (.init(content: .text(text)), .text(text, ranges, marker))
            }
            if length > 0, let text = rangeText(ranges, selected: selected, parameterized: parameterized) {
                guard text.utf8.count <= limit else { return (.init(content: .tooLarge), evidence) }
                return (.init(content: .text(text)), .ranges(ranges, text))
            }
        }
        let emptyField = !editor && selected == "" && !ranges.isEmpty && length == 0 &&
            (role == kAXTextFieldRole || role == kAXTextAreaRole)
        if ranges.count <= 1, !editor, let marker = selectedMarker(values) {
            let webArea = role == "AXWebArea"
            let read = markerSelection(marker, ranges: ranges, webArea: webArea, selected: selected, parameterized: parameterized)
            let proof = Evidence.marker(marker, ranges, read, webArea: webArea)
            if let text = read.text { return (.init(content: .text(text)), proof) }
            if read.length == 0 || (read.length == nil && emptyField) { return (.init(content: .empty), proof) }
            if let length = read.length, length > limit { return (.init(content: .tooLarge), proof) }
            return (fallback, proof)
        }
        return (emptyField ? .init(content: .empty) : fallback, evidence)
    }

    // Chromium exposes the focused DOM node's classes through AXDOMClassList.
    // Use exact editor input markers, not app identity or ancestors: Code's terminal,
    // Find input and webviews also live in the same process but copy ordinary text.
    // https://github.com/microsoft/vscode/blob/main/src/vs/editor/browser/controller/editContext/textArea/textAreaEditContext.ts
    // https://github.com/microsoft/vscode/blob/main/src/vs/editor/browser/controller/editContext/native/nativeEditContext.ts
    static func isEditorInput(classes: [String]) -> Bool {
        !Set(classes).isDisjoint(with: ["inputarea", "native-edit-context", "ime-text-area"])
    }
}
