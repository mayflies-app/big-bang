import Foundation

/// A single question with explicitly chosen evidence. The encoded user message is
/// also the exact input for a retry, independent of changes to the originating note.
public struct FollowUpInput {
    public enum Context: String, CaseIterable, Sendable {
        case source, result, both, selection
    }

    public struct Attachment: Equatable, Sendable {
        public enum Field: String, Sendable { case source, result, selection }
        public let field: Field
        public let text: String
    }

    public let question: String
    public let attachments: [Attachment]
    public let text: String
    public let preset: Preset
    let materialPrefixBytes: Int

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
        let preset = Preset(name: L10n.string(.followUpTitle, language: language),
                            prompt: L10n.string(.followUpPrompt, language: language), shortcut: .unbound)
        try self.init(question: question, attachments: attachments, preset: preset)
    }

    /// An edit cannot pull new material from the parent note or expand the original scope.
    public func replacingQuestion(with question: String) throws -> Self {
        if question.utf8.elementsEqual(self.question.utf8) { return self }
        return try Self(question: question, attachments: attachments, preset: preset)
    }

    private init(question: String, attachments: [Attachment], preset: Preset) throws {
        guard question.utf8.count <= NoteInput.maximumInputBytes else { throw AppError(.inputTooLarge) }
        guard !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AppError(.followUpEmpty) }
        // Keep the chosen material first, in attachment order, so changing the
        // question preserves the input prefix. Only the field names are fixed.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        var data = Data("{".utf8)
        for attachment in attachments {
            data.append(contentsOf: "\"\(attachment.field.rawValue)\":".utf8)
            data.append(try encoder.encode(attachment.text))
            data.append(contentsOf: ",".utf8)
        }
        materialPrefixBytes = data.count - 1 // Keep the comma with the changing question.
        data.append(contentsOf: "\"question\":".utf8)
        data.append(try encoder.encode(question))
        data.append(contentsOf: "}".utf8)
        guard data.count <= NoteInput.maximumInputBytes else { throw AppError(.inputTooLarge) }
        text = String(decoding: data, as: UTF8.self)
        self.question = question
        self.attachments = attachments
        self.preset = preset
    }

    public static func validatedMaterial(_ text: String?) throws -> String {
        guard let text else { throw AppError(.selectionNoteEmpty) }
        guard text.utf8.count <= NoteInput.maximumInputBytes else { throw AppError(.inputTooLarge) }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AppError(.selectionNoteEmpty) }
        return text
    }
}
