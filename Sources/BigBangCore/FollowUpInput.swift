import Foundation

/// An immutable path, independent of open windows. Only the selected root material,
/// completed turns on this path and the new question can become model input.
public struct FollowUpInput {
    public enum Context: String, CaseIterable, Sendable {
        case source, result, both, selection
    }

    public struct Attachment: Equatable, Sendable {
        public enum Field: String, Sendable { case source, result, selection }
        public let field: Field
        public let text: String
    }

    public struct Turn: Encodable, Equatable, Sendable {
        public let question: String
        public let answer: String
    }

    public let question: String
    public let attachments: [Attachment]
    public let history: [Turn]
    /// A flat, bounded snapshot for exact retry, editing and other presets.
    public let text: String
    /// The same fields encoded for a single user message when switching presets.
    let modelText: String
    public let preset: Preset
    /// The initial user message contains the material once. Later turns append
    /// role-separated messages, reusing the previous strings byte for byte.
    public let messages: [[String: String]]
    public let materialPrefixBytes: Int

    public init(context: Context, question: String, source: String, result: String,
                selection: String? = nil, language: AppLanguage) throws {
        let attachments: [Attachment]
        switch context {
        case .source: attachments = [.init(field: .source, text: try Self.validatedMaterial(source))]
        case .result: attachments = [.init(field: .result, text: try Self.validatedMaterial(result))]
        case .both:
            attachments = [.init(field: .source, text: try Self.validatedMaterial(source)),
                           .init(field: .result, text: try Self.validatedMaterial(result))]
        case .selection: attachments = [.init(field: .selection, text: try Self.validatedMaterial(selection))]
        }
        try self.init(question: question, attachments: attachments, history: [], prefix: [],
                      preset: Self.preset(language))
    }

    public func continuing(question: String, answer: String, language: AppLanguage) throws -> Self {
        let turn = Turn(question: self.question, answer: try Self.validatedMaterial(answer))
        return try Self(question: question, attachments: attachments, history: history + [turn],
                        prefix: messages + [["role": "assistant", "content": answer]], preset: Self.preset(language))
    }

    /// Zero starts again from the originally chosen material. A past answer
    /// includes exactly the turns up to that answer, never any later siblings.
    public func branching(after count: Int, question: String, language: AppLanguage) throws -> Self {
        guard (0...history.count).contains(count) else { throw AppError(.readingNotReady) }
        return try Self(question: question, attachments: attachments, history: Array(history.prefix(count)),
                        prefix: Array(messages.prefix(count * 2)), preset: Self.preset(language))
    }

    public func replacingQuestion(with question: String) throws -> Self {
        if question.utf8.elementsEqual(self.question.utf8) { return self }
        return try Self(question: question, attachments: attachments, history: history,
                        prefix: Array(messages.dropLast()), preset: preset)
    }

    private static func preset(_ language: AppLanguage) -> Preset {
        Preset(name: L10n.string(.followUpTitle, language: language),
               prompt: L10n.string(.followUpPrompt, language: language), shortcut: .unbound)
    }

    private init(question: String, attachments: [Attachment], history: [Turn],
                 prefix: [[String: String]], preset: Preset) throws {
        guard question.utf8.count <= NoteInput.maximumInputBytes else { throw AppError(.inputTooLarge) }
        let cleaned = NoteInput.modelText(question)
        guard !cleaned.isEmpty else { throw AppError(.followUpEmpty) }
        text = try Self.encode(attachments, history, question).text
        // Clean individual fields before JSON escaping. Never reinterpret pasted
        // JSON, change assistant bytes or rebuild previously sent messages.
        let material = attachments.map { Attachment(field: $0.field, text: NoteInput.modelText($0.text)) }
        let turns = history.map { Turn(question: NoteInput.modelText($0.question), answer: $0.answer) }
        let payload = try Self.encode(material, turns, cleaned)
        modelText = payload.text
        materialPrefixBytes = payload.prefixBytes
        messages = prefix + [["role": "user", "content": payload.user]]
        self.question = question
        self.attachments = attachments
        self.history = history
        self.preset = preset
    }

    private static func encode(_ attachments: [Attachment], _ history: [Turn], _ question: String) throws
        -> (text: String, prefixBytes: Int, user: String) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        var data = Data("{".utf8)
        for attachment in attachments {
            data.append(contentsOf: "\"\(attachment.field.rawValue)\":".utf8)
            data.append(try encoder.encode(attachment.text))
            data.append(contentsOf: ",".utf8)
        }
        let prefixBytes = data.count - 1
        if !history.isEmpty {
            data.append(contentsOf: "\"history\":".utf8)
            data.append(try encoder.encode(history))
            data.append(contentsOf: ",".utf8)
        }
        let questionStart = data.count
        data.append(contentsOf: "\"question\":".utf8)
        data.append(try encoder.encode(question))
        data.append(contentsOf: "}".utf8)
        guard data.count <= NoteInput.maximumInputBytes else { throw AppError(.inputTooLarge) }
        let text = String(decoding: data, as: UTF8.self)
        let user = history.isEmpty ? text : "{" + String(decoding: data[questionStart...], as: UTF8.self)
        return (text, prefixBytes, user)
    }

    public static func validatedMaterial(_ text: String?) throws -> String {
        guard let text else { throw AppError(.selectionNoteEmpty) }
        guard text.utf8.count <= NoteInput.maximumInputBytes else { throw AppError(.inputTooLarge) }
        guard NoteInput.hasContent(text) else { throw AppError(.selectionNoteEmpty) }
        return text
    }
}
