import ApplicationServices
import Foundation

/// CopyMultipleAttributeValues returns a separate AXError or CFNull for an
/// unavailable slot. In particular, a messaging failure is not an absent subrole.
struct AXAttributeBatch {
    private(set) var values: [String: AnyObject] = [:]
    private(set) var errors: [String: AXError] = [:]

    init(names: [String] = [], slots: [AnyObject] = []) {
        guard slots.count == names.count else {
            for name in names { errors[name] = .failure }
            return
        }
        for (name, slot) in zip(names, slots) {
            if CFGetTypeID(slot) == CFNullGetTypeID() { continue }
            if CFGetTypeID(slot) == AXValueGetTypeID() {
                let value = unsafeBitCast(slot, to: AXValue.self)
                if AXValueGetType(value) == .axError {
                    var error = AXError.failure
                    errors[name] = AXValueGetValue(value, .axError, &error) ? error : .failure
                    continue
                }
            }
            values[name] = slot
        }
    }

    func failed(_ name: String) -> Bool {
        guard let error = errors[name] else { return false }
        return error != .attributeUnsupported && error != .noValue
    }

    mutating func record(_ name: String, _ response: (AXError, CFTypeRef?)) {
        let (status, value) = response
        if status == .success { values[name] = value }
        else { errors[name] = status }
    }
}

/// Immutable AX handles are only compared on the AX worker. No selected text
/// is requested until the first identity and field-safety check succeeds.
struct AXFocusIdentity: @unchecked Sendable {
    static let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXWindowAttribute,
                             kAXFocusedAttribute, kAXTextInputMarkedTextMarkerRangeAttribute]
    enum State: Sendable { case ordinary, secure, composing, invalidated, unknown }

    let role: String?
    private let subrole: String?
    private let window: AXUIElement?
    private let focused: Bool?
    let state: State

    init(_ batch: AXAttributeBatch, systemFocus: Bool = false) {
        role = batch.values[kAXRoleAttribute] as? String
        subrole = batch.values[kAXSubroleAttribute] as? String
        if let value = batch.values[kAXWindowAttribute], CFGetTypeID(value) == AXUIElementGetTypeID() {
            window = unsafeBitCast(value, to: AXUIElement.self)
        } else { window = nil }
        focused = batch.values[kAXFocusedAttribute] as? Bool
        let status = batch.errors[kAXSubroleAttribute]
        // Safari can return a non-focusable document as the system's focused
        // element while AXFocused stays false. Require marker evidence below.
        let webDocument = systemFocus && role == "AXWebArea" && window != nil
        let failedFocus = [kAXFocusedAttribute, kAXWindowAttribute].filter(batch.failed)
        if (focused == false && !webDocument) || batch.failed(kAXTextInputMarkedTextMarkerRangeAttribute) ||
           failedFocus.contains(where: { batch.errors[$0] != .cannotComplete }) {
            state = .invalidated
        } else if subrole == kAXSecureTextFieldSubrole {
            state = .secure
        } else if batch.values[kAXTextInputMarkedTextMarkerRangeAttribute] != nil {
            state = .composing
        } else if !failedFocus.isEmpty {
            // SelectionReader rechecks the target before offering manual input.
            // A timeout alone cannot establish either focus loss or a safe read.
            state = .unknown
        } else if role != nil, subrole != nil || status == .attributeUnsupported || status == .noValue {
            state = .ordinary
        } else {
            state = .unknown
        }
    }

    // Only a system-focused web document can be ordinary with AXFocused false.
    // Choose the required proof before reading any candidate text.
    var requiresMarker: Bool { state == .ordinary && focused == false }

    func matches(_ other: Self) -> Bool {
        guard state == .ordinary, other.state == .ordinary,
              role == other.role, subrole == other.subrole, focused == other.focused else { return false }
        switch (window, other.window) {
        case (nil, nil): return true
        case let (lhs?, rhs?): return CFEqual(lhs, rhs)
        default: return false
        }
    }
}
