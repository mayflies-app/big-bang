import Foundation
import OpenAI
import BigBangCore

// Mutated only by the per-request serial URLSession delegate queue, including onFailure.
private final class ChatUsageTail: @unchecked Sendable {
    var waiting = false
}

/// One request lifecycle and transport policy; protocol adapters only interpret model events.
@MainActor public final class ModelStream {
    private var request: URLSessionDataTask?
    private var session: UUID?
    private var receivedOutput = false
    public init() {}

    public func start(_ input: ModelRequest, onUsage: (@MainActor (ModelUsage) -> Void)? = nil,
                      receive: @escaping @MainActor (StreamEvent) -> Void) throws {
        try input.validateForSending()
        let urlRequest = try input.urlRequest()
        cancel()
        let token = UUID()
        session = token
        receivedOutput = false
        let deliver: @Sendable (StreamEvent, ModelUsage?) -> Void = { [weak self] event, usage in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == token else { return }
                switch event {
                case .completed where !self.receivedOutput:
                    self.cancel()
                    receive(.failed(Self.safeError(ModelProtocolFailure.failed)))
                    return
                case .completed:
                    if let usage { onUsage?(usage) }
                    guard self.session == token else { return }
                    self.cancel()
                case .failed: self.cancel()
                case .delta: self.receivedOutput = true
                }
                receive(event)
            }
        }
        let mode = input.configuration.apiMode
        let decodeJSON: @Sendable (Data) throws -> Void = { data in
            var usage: ModelUsage?
            let events = try ProtocolStreamDecoder.events(fromJSON: data, mode: mode) { usage = $0 }
            for update in events {
                deliver(update, usage)
            }
        }
        let tail = input.configuration.requestsStreamUsage && onUsage != nil ? ChatUsageTail() : nil
        request = SSETransport.start(urlRequest, onJSON: input.configuration.streaming ? nil : decodeJSON, onEvent: { event in
            if tail?.waiting == true {
                guard !event.data.isEmpty else { return false }
                // The stop has already been validated. Ignore any post-stop text or malformed metadata.
                deliver(.completed, ProtocolStreamDecoder.trailingChatUsage(event))
                return true
            }
            var usage: ModelUsage?
            let events = try ProtocolStreamDecoder.events(from: event, mode: mode) { usage = $0 }
            for update in events {
                if case .completed = update, usage == nil, let tail {
                    tail.waiting = true
                    // Never hold a valid answer open for an optional usage frame. The session
                    // token suppresses this fallback after delivery, cancellation or restart.
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) {
                        deliver(.completed, nil)
                    }
                    return false
                }
                deliver(update, usage)
                switch update { case .completed, .failed: return true; case .delta: break }
            }
            return false
        }, onFailure: { error in
            if tail?.waiting == true { deliver(.completed, nil) }
            else { deliver(.failed(Self.safeError(error)), nil) }
        })
    }

    public func cancel() {
        session = nil
        request?.cancel(); request = nil
    }
    deinit { request?.cancel() }

    nonisolated private static func safeError(_ error: Error) -> AppError {
        // Provider messages and arbitrary finish reasons may contain source text or credentials.
        let key: L10n.Key
        switch error {
        case is ModelProtocolFailure: key = .apiOutputLimit
        case let failure as SSETransportFailure:
            switch failure {
            case .invalidEvent: key = .apiDecoding
            case .interrupted: key = .apiInterrupted
            case .http(let status, let code):
                guard let known = code.flatMap(providerErrorKey) ?? httpErrorKey(status) else {
                    return AppError(.apiStatus, String(status))
                }
                key = known
            }
        case let response as APIErrorResponse:
            key = providerErrorKey(response.error.code ?? response.error.type) ?? .apiConfiguration
        case is DecodingError: key = .apiDecoding
        default: key = .apiConnection
        }
        return AppError(key)
    }

    nonisolated private static func providerErrorKey(_ code: String) -> L10n.Key? {
        switch code {
        case "invalid_api_key", "authentication_error": .apiKeyInvalid
        case "insufficient_quota", "rate_limit_exceeded": .apiRateLimit
        case "model_not_found": .apiModelUnavailable
        default: nil
        }
    }

    nonisolated private static func httpErrorKey(_ status: Int) -> L10n.Key? {
        switch status {
        case 400, 422: .apiRejected
        case 401: .apiKeyInvalid
        case 403: .apiForbidden
        case 404: .apiNotFound
        case 429: .apiRateLimit
        default: nil
        }
    }
}

extension ModelRequest {
    public func validateForSending() throws {
        try configuration.validate()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AppError(.selectionEmpty) }
        guard !configuration.requiresAPIKey || !apiKey.isEmpty else { throw AppError(.apiKeyRequired) }
    }
}
