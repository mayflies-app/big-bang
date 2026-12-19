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
        let language = input.configuration.language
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
                    receive(.failed(Self.safeErrorMessage(ModelProtocolFailure.failed, language: language)))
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
            let events = try ProtocolStreamDecoder.events(fromJSON: data, mode: mode, language: language) { usage = $0 }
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
            let events = try ProtocolStreamDecoder.events(from: event, mode: mode, language: language) { usage = $0 }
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
            else { deliver(.failed(Self.safeErrorMessage(error, language: language)), nil) }
        })
    }

    public func cancel() {
        session = nil
        request?.cancel(); request = nil
    }
    deinit { request?.cancel() }

    nonisolated private static func safeErrorMessage(_ error: Error, language: AppLanguage) -> String {
        RuntimeTranslations.message(canonicalErrorMessage(error), language: language)
    }

    nonisolated private static func canonicalErrorMessage(_ error: Error) -> String {
        // Provider messages and arbitrary finish reasons may contain source text or credentials.
        if error is ModelProtocolFailure { return "模型响应失败或已达到输出上限。请复制需要保留的内容后重试。" }
        if let failure = error as? SSETransportFailure {
            switch failure {
            case .invalidEvent: return "无法解析响应，请确认服务支持所选的 API 类型。"
            case .interrupted: return "连接中断，响应可能不完整。请复制需要保留的内容后重试。"
            case .http(let status, let code): return code.flatMap(providerErrorMessage) ?? httpErrorMessage(status)
            }
        }
        if let response = error as? APIErrorResponse {
            return providerErrorMessage(response.error.code ?? response.error.type)
                ?? "请求失败，请检查 API 基础地址、API 类型、模型名称和密钥。"
        }
        if error is DecodingError { return "无法解析响应，请确认服务支持所选的 API 类型。" }
        return "请求失败，请检查网络连接、API 基础地址和服务状态后重试。"
    }

    nonisolated private static func providerErrorMessage(_ code: String) -> String? {
        switch code {
        case "invalid_api_key", "authentication_error": return "API 密钥无效，请在“模型服务”中检查密钥。"
        case "insufficient_quota", "rate_limit_exceeded": return "额度不足或请求过于频繁，请稍后重试。"
        case "model_not_found": return "模型不存在或不可用，请修改模型名称。"
        default: return nil
        }
    }

    nonisolated private static func httpErrorMessage(_ status: Int) -> String {
        switch status {
        case 400, 422: return "服务拒绝了请求，请检查模型名称、API 类型、推理和流式输出设置。"
        case 401: return "API 密钥无效，请在“模型服务”中检查密钥。"
        case 403: return "API 密钥无权访问此服务或模型。"
        case 404: return "接口或模型不存在，请检查 API 基础地址、API 类型和模型名称。"
        case 429: return "额度不足或请求过于频繁，请稍后重试。"
        default: return "API 请求失败（HTTP \(status)），请检查服务状态。"
        }
    }
}

extension ModelRequest {
    public func validateForSending() throws {
        try configuration.validate()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ValidationError("当前没有选中的文本。") }
        guard !configuration.requiresAPIKey || !apiKey.isEmpty else { throw ValidationError("请前往“设置 → 模型服务”保存 API 密钥。") }
    }
}
