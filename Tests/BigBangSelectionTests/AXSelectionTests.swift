import AppKit
import ApplicationServices
import XCTest
@testable import BigBangSelection

final class AXSelectionTests: XCTestCase {
    private func axError(_ status: AXError) -> AXValue {
        var status = status
        return AXValueCreate(.axError, &status)!
    }

    func testBatchSeparatesAttributeErrorsFromValuesAndDoesNotAssumeAnUnknownFieldIsSafe() {
        let names = [kAXRoleAttribute, kAXSubroleAttribute, kAXWindowAttribute, kAXFocusedAttribute]
        func batch(_ subrole: AnyObject) -> AXAttributeBatch {
            AXAttributeBatch(names: names, slots: [kAXTextAreaRole as NSString, subrole, NSNull(), NSNumber(value: true)])
        }
        let ordinary = batch(axError(.attributeUnsupported))
        XCTAssertEqual(ordinary.values[kAXRoleAttribute] as? String, kAXTextAreaRole)
        XCTAssertNil(ordinary.values[kAXWindowAttribute])
        XCTAssertNil(ordinary.values[kAXSubroleAttribute])
        XCTAssertEqual(ordinary.errors[kAXSubroleAttribute], .attributeUnsupported)
        XCTAssertEqual(AXFocusIdentity(ordinary).state, .ordinary)
        XCTAssertEqual(AXFocusIdentity(batch(axError(.noValue))).state, .ordinary)
        XCTAssertEqual(AXFocusIdentity(batch(kAXSecureTextFieldSubrole as NSString)).state, .secure)
        for invalid in [axError(.cannotComplete), axError(.invalidUIElement), NSNumber(value: 1), NSNull()] as [AnyObject] {
            XCTAssertEqual(AXFocusIdentity(batch(invalid)).state, .unknown)
        }
        // A malformed whole batch loses focus identity as well as field safety.
        XCTAssertEqual(AXFocusIdentity(AXAttributeBatch(names: names, slots: [])).state, .invalidated)
    }

    func testFocusIdentityRejectsChangedWindowRoleOrFocusAndActiveComposition() {
        let original = AXUIElementCreateApplication(getpid())
        func identity(window: AXUIElement? = nil, role: String = kAXTextAreaRole, focused: Bool = true,
                      marked: AnyObject? = nil) -> AXFocusIdentity {
            let slots: [AnyObject] = [role as NSString, axError(.noValue), window ?? original,
                                      NSNumber(value: focused), marked ?? axError(.attributeUnsupported)]
            return AXFocusIdentity(AXAttributeBatch(names: AXFocusIdentity.attributes, slots: slots))
        }
        let focus = identity()
        XCTAssertTrue(focus.matches(identity(window: AXUIElementCreateApplication(getpid()))))
        XCTAssertFalse(focus.matches(identity(window: AXUIElementCreateApplication(getpid() + 1))))
        XCTAssertFalse(focus.matches(identity(role: kAXTextFieldRole)))
        XCTAssertFalse(focus.matches(identity(focused: false)))
        XCTAssertEqual(identity(focused: false).state, .invalidated)
        XCTAssertFalse(identity(focused: false).matches(identity(focused: false)))
        XCTAssertEqual(identity(marked: axError(.cannotComplete)).state, .invalidated)
        let composing = identity(marked: range(2, 1))
        XCTAssertEqual(composing.state, .composing)
        XCTAssertFalse(focus.matches(composing))
    }

    func testReadRetriesOnlyTransientAXFailuresWithinOriginalDeadline() {
        let element = AXUIElementCreateApplication(getpid())
        func attempts(_ errors: [AXError], deadline: ContinuousClock.Instant = .now + .seconds(1)) -> Int {
            var calls = 0
            let (status, result): (AXError, CFTypeRef?) = SystemSelectionEnvironment.read(element, deadline: deadline) { value in
                defer { calls += 1 }
                let error = errors[calls]
                if error == .success { value = "ok" as NSString }
                return error
            }
            XCTAssertEqual(status, calls == 0 ? .cannotComplete : errors[calls - 1])
            XCTAssertEqual(result as? String, status == .success ? "ok" : nil)
            return calls
        }
        XCTAssertEqual(attempts([.cannotComplete, .success]), 2)
        XCTAssertEqual(attempts([.cannotComplete, .cannotComplete, .success]), 2)
        XCTAssertEqual(attempts([.invalidUIElement, .success]), 1)
        XCTAssertEqual(attempts([.attributeUnsupported, .success]), 1)
        XCTAssertEqual(attempts([.success], deadline: .now), 0)
    }

    func testOnlyPostedCopyMayWaitForBusySystemFocus() {
        func attempts(_ errors: [AXError], posted: Bool = true, deadline: ContinuousClock.Instant = .now + .seconds(1)) -> Int {
            var count = 0
            let (status, value) = SystemSelectionEnvironment.readSystemFocus(afterCopy: posted, deadline: deadline) { value in
                let error = errors[count]
                count += 1
                value = "ignore failed replies" as NSString
                return error
            }
            XCTAssertEqual(status, count == 0 ? .cannotComplete : errors[count - 1])
            XCTAssertEqual(value != nil, status == .success)
            return count
        }
        XCTAssertEqual(attempts([.cannotComplete, .success], posted: false), 1)
        XCTAssertEqual(attempts([.cannotComplete, .cannotComplete, .success]), 3)
        XCTAssertEqual(attempts([.cannotComplete, .invalidUIElement, .success]), 2)
        XCTAssertEqual(attempts([.noValue, .success]), 1)
        XCTAssertEqual(attempts(Array(repeating: .cannotComplete, count: 6)), 5)
        XCTAssertEqual(attempts([.success], deadline: .now), 0)
    }

    func testFocusTimeoutWithoutCompositionIsUnknownUntilTheTargetIsChecked() {
        for key in [kAXWindowAttribute, kAXFocusedAttribute] {
            func identity(_ error: AXError, marked: AnyObject = NSNull()) -> AXFocusIdentity {
                let names = AXFocusIdentity.attributes
                var slots: [AnyObject] = [kAXTextAreaRole as NSString, axError(.noValue),
                                          AXUIElementCreateApplication(getpid()), NSNumber(value: true), marked]
                slots[names.firstIndex(of: key)!] = axError(error)
                return AXFocusIdentity(AXAttributeBatch(names: names, slots: slots))
            }
            XCTAssertEqual(identity(.cannotComplete).state, .unknown)
            XCTAssertEqual(identity(.invalidUIElement).state, .invalidated)
            XCTAssertEqual(identity(.cannotComplete, marked: range(1, 1)).state, .composing)
            XCTAssertEqual(identity(.cannotComplete, marked: axError(.cannotComplete)).state, .invalidated)
        }
    }

    func testSystemFocusedWebDocumentCanProveItsSelectionEvenWhenAXFocusedIsFalse() {
        let window = AXUIElementCreateApplication(getpid())
        func identity(role: String = "AXWebArea", system: Bool = true, inWindow: Bool = true,
                      subrole: AnyObject? = nil, marked: AnyObject? = nil) -> AXFocusIdentity {
            let slots: [AnyObject] = [role as NSString, subrole ?? axError(.noValue),
                                      inWindow ? window as AnyObject : NSNull(), NSNumber(value: false),
                                      marked ?? axError(.attributeUnsupported)]
            return AXFocusIdentity(AXAttributeBatch(names: AXFocusIdentity.attributes, slots: slots), systemFocus: system)
        }
        let document = identity()
        XCTAssertEqual(document.state, .ordinary)
        XCTAssertTrue(document.matches(identity()))
        XCTAssertFalse(document.matches(identity(system: false)))
        XCTAssertEqual(identity(inWindow: false).state, .invalidated)
        XCTAssertEqual(identity(role: kAXTextAreaRole).state, .invalidated)
        XCTAssertEqual(identity(role: "AXGroup").state, .invalidated)
        XCTAssertEqual(identity(subrole: kAXSecureTextFieldSubrole as NSString).state, .secure)
        XCTAssertEqual(identity(subrole: axError(.cannotComplete)).state, .unknown)
        XCTAssertEqual(identity(marked: range(1, 1)).state, .composing)

        let marker = AXTextMarkerRangeCreateWithBytes(nil, [1], 1, [5], 1)
        let values = [kAXSelectedTextMarkerRangeAttribute: marker]
        func lookup(_ name: String, _ argument: CFTypeRef) -> CFTypeRef? {
            if name == kAXLengthForTextMarkerRangeParameterizedAttribute { return NSNumber(value: 4) }
            return "body" as NSString
        }
        let batch = AXAttributeBatch(names: [kAXSelectedTextMarkerRangeAttribute], slots: [marker])
        let (selection, evidence) = AXSelection.decode(batch, identity: document, parameterized: lookup)
        XCTAssertEqual(selection.content, .text("body"))
        XCTAssertTrue(document.requiresMarker)
        XCTAssertTrue(evidence.matches(values, parameterized: lookup))
        for unproven in [AXAttributeBatch(), batch,
                         AXAttributeBatch(names: [kAXSelectedTextAttribute], slots: ["body" as NSString]),
                         AXAttributeBatch(names: [kAXSelectedTextRangesAttribute], slots: [axError(.cannotComplete)])] {
            XCTAssertEqual(AXSelection.decode(unproven, identity: document) { _, _ in nil }.0.content, .unavailable)
        }
        let moved = AXTextMarkerRangeCreateWithBytes(nil, [2], 1, [6], 1)
        XCTAssertFalse(evidence.matches([kAXSelectedTextMarkerRangeAttribute: moved], parameterized: lookup))
    }

    func testSystemWebFocusUsesMarkerEvenWhenOtherAttributesCanSupplyText() {
        let slots: [AnyObject] = ["AXWebArea" as NSString, axError(.noValue), AXUIElementCreateApplication(getpid()),
                                  NSNumber(value: false), axError(.attributeUnsupported)]
        let document = AXFocusIdentity(AXAttributeBatch(names: AXFocusIdentity.attributes, slots: slots), systemFocus: true)
        let marker = AXTextMarkerRangeCreateWithBytes(nil, [1], 1, [5], 1)
        for ordinary in [nil, range(3, 4)] {
            var values: [String: AnyObject] = [kAXSelectedTextMarkerRangeAttribute: marker, kAXSelectedTextAttribute: "body" as NSString]
            values[kAXSelectedTextRangeAttribute] = ordinary
            let names = Array(values.keys)
            let batch = AXAttributeBatch(names: names, slots: names.map { values[$0]! })
            var calls = [String]()
            func lookup(_ name: String, _ argument: CFTypeRef) -> CFTypeRef? {
                calls.append(name)
                if name == kAXLengthForTextMarkerRangeParameterizedAttribute { return NSNumber(value: 4) }
                return "body" as NSString
            }
            let (selection, evidence) = AXSelection.decode(batch, identity: document, parameterized: lookup)
            XCTAssertEqual(selection.content, .text("body"))
            XCTAssertEqual(calls, [kAXLengthForTextMarkerRangeParameterizedAttribute, kAXStringForTextMarkerRangeParameterizedAttribute])
            XCTAssertTrue(evidence.matches(values, parameterized: lookup))
            XCTAssertTrue(evidence.requiredAttributes.contains(kAXSelectedTextAttribute))
            values[kAXSelectedTextAttribute] = "other" as NSString
            XCTAssertFalse(evidence.matches(values, parameterized: lookup))
            values[kAXSelectedTextAttribute] = "safe" as NSString
            let conflict = AXAttributeBatch(names: names, slots: names.map { values[$0]! })
            XCTAssertEqual(AXSelection.decode(conflict, identity: document, parameterized: lookup).0.content, .unavailable)
            values[kAXSelectedTextAttribute] = "body" as NSString
            values[kAXSelectedTextMarkerRangeAttribute] = AXTextMarkerRangeCreateWithBytes(nil, [2], 1, [6], 1)
            XCTAssertFalse(evidence.matches(values, parameterized: lookup))
        }
    }

    func testWebMarkerLengthCannotDisappearDuringRevalidation() {
        let marker = AXTextMarkerRangeCreateWithBytes(nil, [1], 1, [5], 1)
        let values: [String: AnyObject] = [kAXRoleAttribute: "AXWebArea" as NSString,
                                          kAXSelectedTextRangeAttribute: range(0, 4), kAXSelectedTextMarkerRangeAttribute: marker]
        var length: NSNumber? = 4
        func lookup(_ name: String, _ argument: CFTypeRef) -> CFTypeRef? {
            switch name {
            case kAXLengthForTextMarkerRangeParameterizedAttribute: return length
            case kAXStringForTextMarkerRangeParameterizedAttribute: return "body" as NSString
            default: return nil
            }
        }
        let (_, evidence) = AXSelection.decode(values, parameterized: lookup)
        XCTAssertTrue(evidence.matches(values, parameterized: lookup))
        length = nil
        XCTAssertFalse(evidence.matches(values, parameterized: lookup))
    }

    func testFailureToFetchAllRangesNeverFallsThroughToAutomaticPrimaryText() {
        func batch(_ multi: AnyObject, classes: AnyObject? = nil) -> AXAttributeBatch {
            AXAttributeBatch(names: [kAXSelectedTextRangeAttribute, kAXSelectedTextRangesAttribute,
                                     kAXSelectedTextAttribute, kAXDOMClassListAttribute],
                             slots: [range(0, 2), multi, "ab" as NSString, classes ?? axError(.attributeUnsupported)])
        }
        let identity = AXFocusIdentity(AXAttributeBatch(names: [kAXRoleAttribute, kAXSubroleAttribute],
                                                       slots: [kAXTextAreaRole as NSString, axError(.noValue)]))
        let available = batch(axError(.attributeUnsupported))
        let (selection, evidence) = AXSelection.decode(available, identity: identity) { _, _ in nil }
        XCTAssertEqual(selection.content, .text("ab"))
        XCTAssertTrue(evidence.matches(available))
        for bad in [batch(axError(.cannotComplete)), batch(axError(.invalidUIElement)), batch("bad" as NSString),
                    batch(axError(.noValue), classes: axError(.cannotComplete))] {
            let selection = AXSelection.decode(bad, identity: identity) { _, _ in nil }.0
            XCTAssertEqual(selection.content, .unavailable)
            XCTAssertFalse(evidence.matches(bad))
        }
    }

    @MainActor func testActivationIgnoresCurrentApplicationAndObservationEndsWithCapture() {
        let center = NotificationCenter()
        let current = NSRunningApplication.current
        let original = WorkspaceSelectionObservation(pid: current.processIdentifier, center: center)
        // NSRunningApplication.current can itself report -1 in a CLI test host.
        var other: WorkspaceSelectionObservation? = WorkspaceSelectionObservation(pid: current.processIdentifier &+ 1, center: center)
        let retained = { [weak other] in other != nil }
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil,
                    userInfo: [NSWorkspace.applicationUserInfoKey: current])
        XCTAssertFalse(original.changed)
        XCTAssertEqual(other?.changed, true)
        center.post(name: NSWorkspace.didActivateApplicationNotification, object: nil,
                    userInfo: [NSWorkspace.applicationUserInfoKey: current])
        XCTAssertEqual(other?.changed, true)
        other = nil
        XCTAssertFalse(retained())
    }

    private func range(_ offset: Int, _ count: Int) -> AXValue {
        var value = CFRange(location: offset, length: count)
        return AXValueCreate(.cfRange, &value)!
    }

    func testOnlyAnExplicitEmptyOrdinaryFieldIsConclusive() {
        var values: [String: AnyObject] = [kAXRoleAttribute: kAXTextAreaRole as NSString,
                                          kAXSelectedTextAttribute: "" as NSString,
                                          kAXSelectedTextRangeAttribute: range(2, 0)]
        func empty() -> Bool {
            AXSelection.decode(values) { _, _ in nil }.0.content == .empty
        }
        XCTAssertTrue(empty())
        values[kAXSelectedTextMarkerRangeAttribute] = AXTextMarkerRangeCreateWithBytes(nil, [2], 1, [2], 1)
        XCTAssertTrue(empty())
        values[kAXDOMClassListAttribute] = ["inputarea"] as NSArray
        XCTAssertFalse(empty())
        values[kAXDOMClassListAttribute] = nil
        values[kAXSelectedTextAttribute] = nil
        XCTAssertEqual(AXSelection.decode(values) { _, _ in nil }.0.content, .copy(editor: false))
        values[kAXSelectedTextRangeAttribute] = range(NSNotFound, 0)
        XCTAssertEqual(AXSelection.decode(values) { _, _ in nil }.0.content, .unavailable)
    }

    func testMissingTextUsesRangeAndAmbiguousCaretAllowsOnlyCopy() {
        var values: [String: AnyObject] = [kAXSelectedTextAttribute: "" as NSString,
                                          kAXSelectedTextRangeAttribute: range(0, 0)]
        XCTAssertEqual(AXSelection.decode(values) { _, _ in nil }.0.content, .copy(editor: false))
        values[kAXSelectedTextRangeAttribute] = range(4, 4)
        let selection = AXSelection.decode(values) { name, _ in
            name == kAXStringForRangeParameterizedAttribute ? "真实选区" as NSString : nil
        }.0
        XCTAssertEqual(selection.content, .text("真实选区"))
    }

    func testDiscontiguousSelectionNeverUsesPartialTextAndTracksOffsets() {
        let ranges = [range(1, 2), range(8, 1)]
        var values: [String: AnyObject] = [kAXSelectedTextAttribute: "🌐" as NSString,
                                          kAXSelectedTextRangesAttribute: ranges as NSArray]
        let (result, evidence) = AXSelection.decode(values) { name, value in
            XCTAssertEqual(name, kAXStringForRangeParameterizedAttribute)
            return CFEqual(value, ranges[0]) ? "🌐" as NSString : "文" as NSString
        }
        XCTAssertEqual(result.content, .text("🌐\n文"))
        XCTAssertTrue(evidence.matches(values) { _, value in CFEqual(value, ranges[0]) ? "🌐" as NSString : "文" as NSString })
        XCTAssertFalse(evidence.matches(values) { _, value in CFEqual(value, ranges[0]) ? "🌐" as NSString : "字" as NSString })
        values[kAXSelectedTextRangesAttribute] = [range(2, 2), range(8, 1)] as NSArray
        XCTAssertFalse(evidence.matches(values))
        let partial = AXSelection.decode(values) { _, _ in nil }.0
        XCTAssertEqual(partial.content, .copy(editor: false))
    }

    func testAttributedRangeFallbackAndSingleRangeRevalidation() {
        var values: [String: AnyObject] = [kAXSelectedTextRangeAttribute: range(3, 2)]
        let (result, evidence) = AXSelection.decode(values) { name, _ in
            name == kAXAttributedStringForRangeParameterizedAttribute ? NSAttributedString(string: "🌐") : nil
        }
        XCTAssertEqual(result.content, .text("🌐"))
        XCTAssertTrue(evidence.matches(values) { name, _ in
            name == kAXAttributedStringForRangeParameterizedAttribute ? NSAttributedString(string: "🌐") : nil
        })
        XCTAssertFalse(evidence.matches(values) { _, _ in "🌏" as NSString })
        XCTAssertFalse(evidence.matches(values))
        values[kAXSelectedTextRangeAttribute] = range(4, 2)
        XCTAssertFalse(evidence.matches(values))
        XCTAssertFalse(evidence.matches([:]))
    }

    func testTextOnlyAndSameRangeReplacementInvalidateTheOriginalSelection() {
        for rangeValue in [nil, range(0, 3)] {
            var values: [String: AnyObject] = [kAXSelectedTextAttribute: "one" as NSString]
            values[kAXSelectedTextRangeAttribute] = rangeValue
            let evidence = AXSelection.decode(values) { _, _ in nil }.1
            XCTAssertTrue(evidence.matches(values))
            values[kAXSelectedTextAttribute] = "two" as NSString
            XCTAssertFalse(evidence.matches(values))
        }
    }

    func testEqualTextAtADifferentWebMarkerDoesNotValidateThePreviousSelection() {
        var values: [String: AnyObject] = [
            kAXSelectedTextAttribute: "same" as NSString,
            kAXSelectedTextMarkerRangeAttribute: AXTextMarkerRangeCreateWithBytes(nil, [1], 1, [5], 1)
        ]
        let (selection, evidence) = AXSelection.decode(values) { _, _ in
            XCTFail("Direct text needs no parameterized lookup")
            return nil
        }
        XCTAssertEqual(selection.content, .text("same"))
        XCTAssertTrue(evidence.requiredAttributes.contains(kAXSelectedTextMarkerRangeAttribute))
        XCTAssertTrue(evidence.matches(values))
        values[kAXSelectedTextMarkerRangeAttribute] = AXTextMarkerRangeCreateWithBytes(nil, [7], 1, [11], 1)
        XCTAssertFalse(evidence.matches(values))
        values[kAXSelectedTextMarkerRangeAttribute] = nil
        XCTAssertFalse(evidence.matches(values))
    }

    func testOversizedRangeDoesNotFetchText() {
        let values = [kAXSelectedTextRangeAttribute: range(0, 100_001)]
        let result = AXSelection.decode(values) { _, _ in
            XCTFail("Oversized ranges must not be materialized")
            return nil
        }.0
        XCTAssertEqual(result.content, .tooLarge)
    }

    func testUnorderedRangesUseDocumentOrderAndPreserveSourceLineEndings() {
        let first = range(2, 3), second = range(10, 2)
        var values: [String: AnyObject] = [kAXSelectedTextRangesAttribute: [second, first] as NSArray,
                                          kAXSelectedTextAttribute: " 🌐\r\n文 " as NSString]
        func piece(_ name: String, _ value: CFTypeRef) -> CFTypeRef? {
            CFEqual(value, first) ? " 🌐" as NSString : "文 " as NSString
        }
        let (selection, evidence) = AXSelection.decode(values, parameterized: piece)
        XCTAssertEqual(selection.content, .text(" 🌐\r\n文 "))
        values[kAXSelectedTextRangesAttribute] = [first, second] as NSArray
        XCTAssertTrue(evidence.matches(values, parameterized: piece))
        values[kAXSelectedTextAttribute] = "文 " as NSString
        XCTAssertEqual(AXSelection.decode(values, parameterized: piece).0.content, .text(" 🌐\n文 "))
    }

    func testTruncationCannotBeAcceptedAsACompleteSelection() {
        let values: [String: AnyObject] = [kAXSelectedTextRangeAttribute: range(3, 3),
                                          kAXSelectedTextAttribute: "a" as NSString]
        let (selection, _) = AXSelection.decode(values) { _, _ in "a" as NSString }
        XCTAssertEqual(selection.content, .copy(editor: false))
        let (complete, _) = AXSelection.decode(values) { name, _ in
            name == kAXStringForRangeParameterizedAttribute ? "a🌐" as NSString : nil
        }
        XCTAssertEqual(complete.content, .text("a🌐"))
    }

    func testMalformedOverlappingAndExcessiveRangesNeverUsePrimarySelectionOrMarker() {
        for ranges in [[range(1, 3), range(2, 3)], [range(0, 1), range(NSNotFound, 0)],
                       (0...64).map { range($0, 1) }] {
            let values: [String: AnyObject] = [kAXSelectedTextRangesAttribute: ranges as NSArray,
                kAXSelectedTextAttribute: "a" as NSString,
                kAXSelectedTextMarkerRangeAttribute: AXTextMarkerRangeCreateWithBytes(nil, [0], 1, [1], 1)]
            let selection = AXSelection.decode(values) { _, _ in XCTFail("Invalid ranges"); return nil }.0
            XCTAssertEqual(selection.content, .unavailable)
        }
    }

    func testMarkerLengthRejectsCaretAndOversizeBeforeReadingContent() {
        let values: [String: AnyObject] = [kAXSelectedTextMarkerRangeAttribute: AXTextMarkerRangeCreateWithBytes(nil, [0], 1, [1], 1)]
        for length in [0, 100_001] {
            let result = AXSelection.decode(values) { name, _ in
                XCTAssertEqual(name, kAXLengthForTextMarkerRangeParameterizedAttribute)
                return NSNumber(value: length)
            }.0
            XCTAssertEqual(result.content, length == 0 ? .empty : .tooLarge)
        }
    }

    func testAttributedMarkerRecoversFailedSingleRangeAndRevalidatesLengthAndText() {
        var values: [String: AnyObject] = [kAXSelectedTextRangeAttribute: range(3, 2),
                                          kAXSelectedTextMarkerRangeAttribute: AXTextMarkerRangeCreateWithBytes(nil, [0], 1, [1], 1)]
        var length = 2, content = "🌐"
        func lookup(_ name: String, _ argument: CFTypeRef) -> CFTypeRef? {
            switch name {
            case kAXLengthForTextMarkerRangeParameterizedAttribute: return NSNumber(value: length)
            case kAXStringForTextMarkerRangeParameterizedAttribute: return "" as NSString
            case kAXAttributedStringForTextMarkerRangeParameterizedAttribute: return NSAttributedString(string: content)
            default: return nil
            }
        }
        let (result, evidence) = AXSelection.decode(values, parameterized: lookup)
        XCTAssertEqual(result.content, .text("🌐"))
        XCTAssertTrue(evidence.matches(values, parameterized: lookup))
        length = 3
        XCTAssertFalse(evidence.matches(values, parameterized: lookup))
        length = 2
        content = "🌏"
        XCTAssertFalse(evidence.matches(values, parameterized: lookup))
        content = "🌐"
        values[kAXSelectedTextRangeAttribute] = range(8, 2)
        XCTAssertFalse(evidence.matches(values, parameterized: lookup))
    }

    func testFocusedDocumentChecksBothTextSourcesBeforeReturningDirectText() {
        let marker = AXTextMarkerRangeCreateWithBytes(nil, [1], 1, [5], 1)
        var rendered = "body"
        func lookup(_ name: String, _ argument: CFTypeRef) -> CFTypeRef? {
            switch name {
            case kAXLengthForTextMarkerRangeParameterizedAttribute: return NSNumber(value: 4)
            case kAXStringForTextMarkerRangeParameterizedAttribute: return rendered as NSString
            default: return nil
            }
        }
        for role in ["AXWebArea", "AXGroup"] {
            var values: [String: AnyObject] = [kAXRoleAttribute: role as NSString,
                kAXStartTextMarkerAttribute: AXTextMarkerRangeCopyStartMarker(marker),
                kAXEndTextMarkerAttribute: AXTextMarkerRangeCopyEndMarker(marker),
                kAXSelectedTextMarkerRangeAttribute: marker, kAXSelectedTextAttribute: "body" as NSString]
            for ordinary in [nil, range(0, 4)] {
                values[kAXSelectedTextRangeAttribute] = ordinary
                rendered = "body"
                let (selection, evidence) = AXSelection.decode(values, parameterized: lookup)
                XCTAssertEqual(selection.content, .text("body"))
                rendered = "else"
                XCTAssertFalse(evidence.matches(values, parameterized: lookup))
                XCTAssertEqual(AXSelection.decode(values, parameterized: lookup).0.content, .unavailable)
            }
            values[kAXSelectedTextAttribute] = nil
            values[kAXSelectedTextRangeAttribute] = range(0, 3)
            XCTAssertEqual(AXSelection.decode(values, parameterized: lookup).0.content, .unavailable)
            values[kAXSelectedTextRangeAttribute] = nil
            rendered = "abc"
            XCTAssertEqual(AXSelection.decode(values, parameterized: lookup).0.content, .unavailable)
            XCTAssertEqual(AXSelection.decode(values) { _, _ in nil }.0.content, .unavailable)
        }
    }

    func testRenderedSelectionInFocusedDocumentDescendant() {
        let marker = AXTextMarkerRangeCreateWithBytes(nil, [1], 1, [5], 1)
        var values: [String: AnyObject] = [kAXRoleAttribute: "AXGroup" as NSString,
                                          kAXSelectedTextMarkerRangeAttribute: marker]
        let bounds = AXTextMarkerRangeCreateWithBytes(nil, [0], 1, [9], 1)
        values[kAXStartTextMarkerAttribute] = AXTextMarkerRangeCopyStartMarker(bounds)
        values[kAXEndTextMarkerAttribute] = AXTextMarkerRangeCopyEndMarker(bounds)
        var rendered = "• body"
        func lookup(_ name: String, _ argument: CFTypeRef) -> CFTypeRef? {
            switch name {
            case kAXLengthForTextMarkerRangeParameterizedAttribute: return NSNumber(value: 4)
            case kAXStringForTextMarkerRangeParameterizedAttribute: return rendered as NSString
            case kAXAttributedStringForTextMarkerRangeParameterizedAttribute: return NSAttributedString(string: rendered)
            default: return nil
            }
        }
        let (result, evidence) = AXSelection.decode(values, parameterized: lookup)
        XCTAssertEqual(result.content, .text(rendered))
        XCTAssertTrue(evidence.matches(values, parameterized: lookup))
        let names = AXSelection.attributes(for: "AXGroup")
        let identity = AXFocusIdentity(AXAttributeBatch(names: [kAXRoleAttribute, kAXSubroleAttribute, kAXFocusedAttribute],
                                                       slots: ["AXGroup" as NSString, "AXLandmarkMain" as NSString, NSNumber(value: true)]))
        func batch(_ editability: AnyObject) -> AXAttributeBatch {
            AXAttributeBatch(names: names, slots: names.map { name in
                name == kAXEditableAncestorAttribute ? editability : values[name] ?? NSNull()
            })
        }
        for key in [kAXStartTextMarkerAttribute, kAXEndTextMarkerAttribute, kAXEditableAncestorAttribute] {
            XCTAssertTrue(names.contains(key))
            XCTAssertTrue(evidence.requiredAttributes.contains(key))
            XCTAssertFalse(AXSelection.attributes(for: kAXTextAreaRole).contains(key))
        }
        let ordinary = batch(axError(.noValue))
        XCTAssertEqual(AXSelection.decode(ordinary, identity: identity, parameterized: lookup).0.content, .text(rendered))
        XCTAssertTrue(evidence.matches(ordinary, parameterized: lookup))
        let failed = batch(axError(.cannotComplete))
        XCTAssertEqual(AXSelection.decode(failed, identity: identity, parameterized: lookup).0.content, .unavailable)
        XCTAssertFalse(evidence.matches(failed, parameterized: lookup))
        for role in ["AXGroup", kAXStaticTextRole, "AXHeading"] {
            values[kAXRoleAttribute] = role as NSString
            XCTAssertEqual(AXSelection.decode(values, parameterized: lookup).0.content, .text(rendered))
        }
        for key in [kAXStartTextMarkerAttribute, kAXEndTextMarkerAttribute, kAXEditableAncestorAttribute] {
            var invalid = values
            invalid[key] = key == kAXEditableAncestorAttribute ? AXUIElementCreateApplication(getpid()) : nil
            XCTAssertFalse(evidence.matches(invalid, parameterized: lookup))
            XCTAssertEqual(AXSelection.decode(invalid, parameterized: lookup).0.content, .unavailable)
        }
        values[kAXRoleAttribute] = kAXTextAreaRole as NSString
        XCTAssertEqual(AXSelection.decode(values, parameterized: lookup).0.content, .unavailable)
        rendered = "body"
        XCTAssertEqual(AXSelection.decode(values, parameterized: lookup).0.content, .text(rendered))
    }

    func testWebMarkerPreservesRenderedTextRegardlessOfListStyle() {
        let marker = AXTextMarkerRangeCreateWithBytes(nil, [0], 1, [9], 1)
        let values: [String: AnyObject] = [kAXRoleAttribute: "AXWebArea" as NSString,
                                          kAXSelectedTextMarkerRangeAttribute: marker]
        let length = "iOS\n中文\n🌐".utf16.count
        for prefix in ["• ", "◦ ", "■ ", "12. ", "a. ", "第十条、", "🗂️\t"] {
            let selected = "iOS\n\(prefix)中文\n\(prefix)🌐"
            var reported = length, plain = selected, attributed = selected
            func lookup(_ name: String, _ argument: CFTypeRef) -> CFTypeRef? {
                switch name {
                case kAXLengthForTextMarkerRangeParameterizedAttribute: return NSNumber(value: reported)
                case kAXStringForTextMarkerRangeParameterizedAttribute: return plain as NSString
                case kAXAttributedStringForTextMarkerRangeParameterizedAttribute: return NSAttributedString(string: attributed)
                default: return nil
                }
            }
            let (result, evidence) = AXSelection.decode(values, parameterized: lookup)
            XCTAssertEqual(result.content, .text(selected))
            XCTAssertTrue(evidence.matches(values, parameterized: lookup))
            reported += 1
            XCTAssertFalse(evidence.matches(values, parameterized: lookup))
            reported = length
            attributed = selected.replacingOccurrences(of: "🌐", with: "🌏")
            XCTAssertFalse(evidence.matches(values, parameterized: lookup))
            plain = attributed
            XCTAssertFalse(evidence.matches(values, parameterized: lookup))
            plain = selected
            attributed = selected
            var moved = values
            moved[kAXSelectedTextMarkerRangeAttribute] = AXTextMarkerRangeCreateWithBytes(nil, [1], 1, [10], 1)
            XCTAssertFalse(evidence.matches(moved, parameterized: lookup))
        }
    }

    func testRenderedWebTextRequiresConsistentEvidenceAndCannotOverrideAnOrdinaryRange() {
        let marker = AXTextMarkerRangeCreateWithBytes(nil, [1], 1, [5], 1)
        var values: [String: AnyObject] = [kAXRoleAttribute: "AXWebArea" as NSString,
                                          kAXSelectedTextMarkerRangeAttribute: marker]
        func read(_ plain: String, _ attributed: String?) -> String? {
            let selection = AXSelection.decode(values) { name, _ in
                switch name {
                case kAXLengthForTextMarkerRangeParameterizedAttribute: return NSNumber(value: 4)
                case kAXStringForTextMarkerRangeParameterizedAttribute: return plain as NSString
                case kAXAttributedStringForTextMarkerRangeParameterizedAttribute:
                    return attributed.map { NSAttributedString(string: $0) }
                default: return nil
                }
            }.0
            if case .text(let text) = selection.content { return text }
            return nil
        }
        let rendered = "1. body"
        XCTAssertEqual(read(rendered, rendered), rendered)
        XCTAssertNil(read(rendered, nil))
        XCTAssertNil(read(rendered, "body"))
        XCTAssertNil(read("1. café", "1. cafe\u{301}"))
        XCTAssertNil(read("abc", "abc"))
        let oversized = String(repeating: "文", count: 34_000)
        XCTAssertNil(read(oversized, oversized))
        values[kAXSelectedTextRangeAttribute] = range(0, 0)
        XCTAssertEqual(read(rendered, rendered), rendered)
        values[kAXSelectedTextRangeAttribute] = range(0, 4)
        XCTAssertNil(read(rendered, rendered))
        values[kAXSelectedTextRangeAttribute] = nil
        values[kAXRoleAttribute] = kAXTextAreaRole as NSString
        XCTAssertNil(read(rendered, rendered))
        values[kAXRoleAttribute] = "AXWebArea" as NSString
        values[kAXSelectedTextMarkerRangeAttribute] = AXTextMarkerRangeCreateWithBytes(nil, [1], 1, [1], 1)
        XCTAssertNil(read(rendered, rendered))
    }

    func testWebMarkerCanSupplySelectionAndDetectChangesWithoutAnAppAllowlist() {
        func marker(_ end: UInt8) -> AXTextMarkerRange {
            AXTextMarkerRangeCreateWithBytes(nil, [0], 1, [end], 1)
        }
        var values: [String: AnyObject] = [kAXSelectedTextMarkerRangeAttribute: marker(4)]
        let (result, evidence) = AXSelection.decode(values) { name, _ in
            if name == kAXLengthForTextMarkerRangeParameterizedAttribute { return nil }
            XCTAssertEqual(name, kAXStringForTextMarkerRangeParameterizedAttribute)
            return "网页选区" as NSString
        }
        XCTAssertEqual(result.content, .text("网页选区"))
        XCTAssertTrue(evidence.matches([kAXSelectedTextMarkerRangeAttribute: marker(4)]) { _, _ in "网页选区" as NSString })
        XCTAssertFalse(evidence.matches(values) { _, _ in "选区变化" as NSString })
        XCTAssertFalse(evidence.matches(values))
        XCTAssertFalse(evidence.matches([kAXSelectedTextMarkerRangeAttribute: marker(5)]))
        values[kAXDOMClassListAttribute] = ["native-edit-context"] as NSArray
        let editor = AXSelection.decode(values) { _, _ in
            XCTFail("Hidden editor inputs must not use document markers")
            return nil
        }.0
        XCTAssertEqual(editor.content, .copy(editor: true))
    }
}
