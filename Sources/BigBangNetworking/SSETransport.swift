import Foundation

struct SSEEvent: Sendable {
    let name: String
    let data: Data
}

enum SSETransportFailure: Error {
    case invalidEvent, interrupted
    case http(status: Int, code: String?)
}

/// Both API protocols share request isolation, bounded framing, and cancellation semantics.
enum SSETransport {
    static let maxLineBytes = 2_000_000
    static let maxEventBytes = 2_000_000
    static let maxJSONBytes = 2_000_000
    static let maxErrorBodyBytes = 65_536

    static func start(_ request: URLRequest,
                      onJSON: (@Sendable (Data) throws -> Void)? = nil,
                      onEvent: @escaping @Sendable (SSEEvent) throws -> Bool,
                      onFailure: @escaping @Sendable (Error) -> Void) -> URLSessionDataTask {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = request.timeoutInterval
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData

        // URLSession creates a serial delegate queue when none is supplied.
        let delegate = SSETransportDelegate(onJSON: onJSON, onEvent: onEvent, onFailure: onFailure)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        var isolatedRequest = request
        isolatedRequest.cachePolicy = .reloadIgnoringLocalCacheData
        let task = session.dataTask(with: isolatedRequest)
        task.resume()
        return task
    }
}

/// Mutable state is confined to this request's serial delegate queue.
private final class SSETransportDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let onJSON: (@Sendable (Data) throws -> Void)?
    private let onEvent: @Sendable (SSEEvent) throws -> Bool
    private let onFailure: @Sendable (Error) -> Void
    private var parser = SSEFrameParser()
    private var status: Int?
    private var bufferedBody = Data()
    private var terminal = false

    init(onJSON: (@Sendable (Data) throws -> Void)?,
         onEvent: @escaping @Sendable (SSEEvent) throws -> Bool,
         onFailure: @escaping @Sendable (Error) -> Void) {
        self.onJSON = onJSON
        self.onEvent = onEvent
        self.onFailure = onFailure
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard !terminal else { completionHandler(.cancel); return }
        guard let response = response as? HTTPURLResponse else {
            fail(SSETransportFailure.invalidEvent)
            completionHandler(.cancel)
            return
        }
        status = response.statusCode
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !terminal, let status else { return }
        guard (200..<300).contains(status) else {
            guard data.count <= SSETransport.maxErrorBodyBytes - bufferedBody.count else {
                // A truncated error body cannot be trusted for classification; keep only HTTP status.
                fail(SSETransportFailure.http(status: status, code: nil), cancelling: dataTask)
                return
            }
            bufferedBody.append(data)
            return
        }
        do {
            if onJSON != nil {
                guard data.count <= SSETransport.maxJSONBytes - bufferedBody.count else {
                    throw SSETransportFailure.invalidEvent
                }
                bufferedBody.append(data)
            } else if try parser.append(data, receive: onEvent) {
                terminal = true
                // Protocol completion need not wait for a provider to close its connection.
                dataTask.cancel()
            }
        } catch {
            fail(error, cancelling: dataTask)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }
        guard !terminal else { return }
        if let status, !(200..<300).contains(status) {
            fail(SSETransportFailure.http(status: status, code: Self.safeErrorCode(bufferedBody)))
        } else if let onJSON, error == nil, status != nil {
            do {
                try onJSON(bufferedBody)
                terminal = true
            } catch { fail(error) }
        } else {
            // Do not flush unfinished SSE lines/events on EOF, or infer protocol completion from it.
            fail(error ?? SSETransportFailure.interrupted)
        }
    }

    private func fail(_ error: Error, cancelling task: URLSessionTask? = nil) {
        guard !terminal else { return }
        terminal = true
        task?.cancel()
        onFailure(error)
    }

    private static func safeErrorCode(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = object["error"] as? [String: Any] else { return nil }
        let allowed = ["invalid_api_key", "authentication_error", "insufficient_quota",
                       "rate_limit_exceeded", "model_not_found"]
        for field in ["code", "type"] {
            if let code = error[field] as? String, allowed.contains(code) { return code }
        }
        return nil
    }
}

private struct SSEFrameParser {
    private var line: [UInt8] = []
    private var data = Data()
    private var eventName = "message"
    private var hasData = false
    private var firstLine = true
    private var skipLF = false

    mutating func append(_ chunk: Data, receive: (SSEEvent) throws -> Bool) throws -> Bool {
        try chunk.withUnsafeBytes { bytes in
            var start = 0
            while start < bytes.count {
                if skipLF {
                    skipLF = false
                    if bytes[start] == 10 { start += 1; continue }
                }
                let remaining = SSETransport.maxLineBytes - line.count
                let end = bytes[start...].prefix(remaining + 1).firstIndex { $0 == 10 || $0 == 13 } ?? bytes.count
                guard end - start <= remaining else { throw SSETransportFailure.invalidEvent }
                line.append(contentsOf: bytes[start..<end])
                if let event = try parseLine(complete: end < bytes.count), try receive(event) { return true }
                guard end < bytes.count else { break }
                firstLine = false
                skipLF = bytes[end] == 13
                line.removeAll(keepingCapacity: true)
                start = end + 1
            }
            return false
        }
    }

    private mutating func parseLine(complete: Bool) throws -> SSEEvent? {
        let bytes = line.dropFirst(firstLine && line.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0)
        // A pending field only affects the budget once its data: prefix is unambiguous.
        if !complete && !bytes.starts(with: "data:".utf8) { return nil }
        let separator = bytes.firstIndex(of: 58) ?? bytes.endIndex
        let field = bytes[..<separator]
        var value = bytes[separator...].dropFirst()
        if value.first == 32 { value = value.dropFirst() }
        if field.elementsEqual("data".utf8) {
            // Reject an oversized event even if the provider withholds its newline.
            guard data.count + (hasData ? 1 : 0) + value.count <= SSETransport.maxEventBytes else {
                throw SSETransportFailure.invalidEvent
            }
            guard complete else { return nil }
            if hasData { data.append(10) }
            data.append(contentsOf: value)
            hasData = true
        } else if field.elementsEqual("event".utf8) {
            guard let name = String(bytes: value, encoding: .utf8) else { throw SSETransportFailure.invalidEvent }
            eventName = name
        } else if bytes.isEmpty {
            defer { eventName = "message"; data = Data(); hasData = false }
            guard hasData else { return nil }
            guard String(data: data, encoding: .utf8) != nil else { throw SSETransportFailure.invalidEvent }
            return SSEEvent(name: eventName.isEmpty ? "message" : eventName, data: data)
        }
        return nil
    }
}
