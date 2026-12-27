import Foundation

/// The editor, selection checks and retries keep the original UTF-8. Only user
/// material crossing the model boundary goes through this transformation.
public enum NoteInput {
    public static let maximumInputBytes = 100_000

    /// Avoid rebuilding a long draft on every keystroke.
    public static func hasContent(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if isEscape(scalar) { return removingTerminalEscapes(text).unicodeScalars.contains(where: isContent) }
            if isContent(scalar) { return true }
        }
        return false
    }

    public static func modelText(_ text: String) -> String {
        // A Swift Character treats CRLF as one newline, including in pasted code.
        let lines = removingTerminalEscapes(text).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var fence: Fence?
        var table = 0..<0
        var blank = false, hardBreak = false
        for (index, raw) in lines.enumerated() {
            if let open = fence {
                result.append("\n")
                if let end = open.closingLine(raw) {
                    result += end
                    fence = nil
                } else {
                    result += raw
                }
                continue
            }
            if index >= table.upperBound, raw.utf8.contains(9) {
                table = tableRows(lines, startingAt: index)
            }
            let tabular = table.contains(index)
            guard tabular || raw.unicodeScalars.contains(where: isContent) else {
                blank = true
                continue
            }
            let line = cleanLine(raw, keepingTabs: tabular)
            fence = Fence(line)
            if result.isEmpty {
                // Keep the opener aligned with its closing fence, and retain
                // the first indent when the selection starts inside code.
                let indented = isIndented(line) && lines.dropFirst(index + 1).first(where: {
                    $0.unicodeScalars.contains(where: isContent)
                }).map { isIndented(cleanLine($0, keepingTabs: false)) } == true
                if fence != nil || indented { result += line }
                else {
                    result.unicodeScalars.append(contentsOf: line.unicodeScalars.drop {
                        $0.properties.isWhitespace && (!tabular || $0 != "\t")
                    })
                }
            } else {
                if hardBreak && !blank { result += "  " }
                result += blank ? "\n\n" : "\n"
                result += line
            }
            blank = false
            hardBreak = fence == nil && raw.hasSuffix("  ")
        }
        return result
    }

    private static func isIndented(_ line: Substring) -> Bool {
        line.utf8.first == 9 || line.utf8.starts(with: [32, 32])
    }

    // A row of empty cells still defines the table width. Scan each run once,
    // including tab-only runs that have no usable text anywhere.
    private static func tableRows(_ lines: [Substring], startingAt index: Int) -> Range<Int> {
        func tabs(_ line: Substring) -> Int { line.utf8.reduce(0) { $0 + ($1 == 9 ? 1 : 0) } }
        let count = tabs(lines[index])
        let rows = lines[index...].prefix { row in
            tabs(row) == count && Fence(cleanLine(row, keepingTabs: false)) == nil
        }
        guard rows.count > 1, rows.contains(where: { $0.unicodeScalars.contains(where: isContent) }) else {
            return rows.endIndex..<rows.endIndex
        }
        return rows.indices
    }

    private static func isContent(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.isASCII { return scalar.value > 32 && scalar.value < 127 }
        return !scalar.properties.isWhitespace && !scalar.properties.isDefaultIgnorableCodePoint && !isNoise(scalar)
    }

    private static func isNoise(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        // C0/C1 controls except tab (lines have already been split), soft hyphen,
        // zero-width space, word joiner, BOM and attachment placeholders.
        case 0..<9, 10...31, 127...159, 0x00AD, 0x200B, 0x2060, 0xFEFF, 0xFFFC:
            return true
        default:
            return false
        }
    }

    private static func cleanLine(_ raw: Substring, keepingTabs: Bool) -> Substring {
        // A blanket removal of format characters breaks emoji and scripts
        // using joiners. Preserve combining marks and the original Unicode form.
        var line = ""
        for scalar in raw.unicodeScalars where !isNoise(scalar) {
            switch scalar {
            case "\u{A0}", "\u{202F}": line.append(" ")
            default: line.unicodeScalars.append(scalar)
            }
        }
        let scalars = line.unicodeScalars
        guard let end = scalars.lastIndex(where: {
            !$0.properties.isWhitespace || (keepingTabs && $0 == "\t")
        }) else { return "" }
        return line[..<scalars.index(after: end)]
    }

    private static func isEscape(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "\u{1B}" || scalar == "\u{9B}" || scalar == "\u{9D}"
    }

    private static func removingTerminalEscapes(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isEscape) else { return text }
        // Strip complete CSI sequences and OSC 8 link wrappers. Keep the label
        // and never consume the next line after an incomplete escape.
        let csi = #"(?:\x1B\[|\x9B)[0-?]*[ -/]*[@-~]"#
        let link = #"(?:\x1B\]|\x9D)8;[^\x07\x1B\x9C;\r\n]*;[^\x07\x1B\x9C\r\n]*(?:\x07|\x1B\\|\x9C)"#
        return text.replacingOccurrences(of: csi + "|" + link, with: "", options: .regularExpression)
    }

    private struct Fence {
        let marker: Unicode.Scalar
        let length: Int
        let indentation: Substring

        init?(_ line: Substring) {
            let content = line.unicodeScalars.drop { $0.properties.isWhitespace }
            guard let first = content.first, first == "`" || first == "~" else { return nil }
            let run = content.prefix { $0 == first }
            // As in the Markdown renderer, a backtick inside the info string
            // rules out a block opener.
            guard run.count >= 3, first != "`" || !content[run.endIndex...].contains(first) else { return nil }
            marker = first
            length = run.count
            indentation = line[..<content.startIndex]
        }

        func closingLine(_ raw: Substring) -> Substring? {
            guard raw.unicodeScalars.first(where: { !$0.properties.isWhitespace && !isNoise($0) }) == marker else {
                return nil
            }
            let line = cleanLine(raw, keepingTabs: false)
            let end = line.unicodeScalars.drop { $0.properties.isWhitespace }
            // Four spaces or a tab normally introduce literal code. A nested
            // fence can still close at the indentation of its own opener.
            let indent = line[..<end.startIndex]
            guard indent == indentation || (indent.count < 4 && !indent.contains("\t")) else { return nil }
            return end.count >= length && end.allSatisfy { $0 == marker } ? line : nil
        }
    }
}
