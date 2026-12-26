import Foundation

/// 客户端 Key 走本机 CPA；单账号不能走会轮询的公开端点，也不能用缓冲整包的 management/api-call。
nonisolated struct CLIProxyStreamProbe: Sendable {
    typealias Object = [String: Any]
    enum Format: Sendable { case responses, messages, chat, google }
    let url: URL
    let format: Format
    let key: String
    var headers: [String: String] = [:]
    var proxy: String = ""
    var project: String?
    var aliases: [CLIProxyOpenAICompatibleProvider.Model] = []

    enum Failure: Error {
        case target, credential, proxy, invalid, empty, interrupted, upstream, http(Int)
        @MainActor var message: String {
            switch self {
            case .target: L("Target unavailable. Refresh the account list.", "目标不可用，请刷新账号列表。")
            case .credential: L("Check the selected account or key.", "请检查所选账号的登录状态或密钥。")
            case .proxy: L("The upstream proxy is unsupported for testing.", "流式测试不支持当前上游代理配置。")
            case .invalid: L("Expected an event stream.", "未收到有效的流式响应。")
            case .empty: L("The stream returned no text.", "流已结束，未收到回复正文。")
            case .interrupted: L("The stream ended unexpectedly.", "流式响应中途断开。")
            case .upstream: L("The model reported a stream error.", "模型返回流式错误，未完成生成。")
            case .http(let code):
                switch code {
                case 401, 403: "HTTP \(code) · " + L("Check sign-in, key or model access.", "请检查账号登录、密钥或模型权限。")
                case 429: "HTTP 429 · " + L("Rate or quota limit reached.", "触发限流或额度不足。")
                case 400, 404: "HTTP \(code) · " + L("Check model and endpoint.", "请检查模型名称和接口地址。")
                default: "HTTP \(code) · " + HTTPURLResponse.localizedString(forStatusCode: code)
                }
            }
        }
    }

    static func client(baseURL: URL, entry: CLIProxyClientKeyEntry) throws -> Self {
        guard entry.enabled, baseURL.host == "127.0.0.1" else { throw Failure.target }
        return Self(url: baseURL.appendingPathComponent("v1/chat/completions"), format: .chat,
                    key: entry.key, proxy: "direct")
    }

    static func upstream(kind: CLIProxyUpstreamKind, baseURL: String, key: String,
                         headers: [String: String], proxy: String,
                         models: [CLIProxyOpenAICompatibleProvider.Model]) throws -> Self {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var url = URL(string: base), let scheme = url.scheme?.lowercased(),
              ["https", "http"].contains(scheme), url.host != nil, url.user == nil,
              url.password == nil, url.query == nil, url.fragment == nil else { throw Failure.target }
        let format: Format
        switch kind {
        case .codex:
            format = .responses
            if !url.path.hasSuffix("/responses") { url.appendPathComponent("responses") }
        case .claude:
            format = .messages
            if !url.path.hasSuffix("/v1/messages") {
                url.appendPathComponent(url.path.hasSuffix("/v1") ? "messages" : "v1/messages")
            }
        case .openAICompatibility:
            format = .chat
            if !url.path.hasSuffix("/chat/completions") { url.appendPathComponent("chat/completions") }
        }
        return Self(url: url, format: format, key: key, headers: headers, proxy: proxy, aliases: models)
    }

    static func account(provider: String, data: Data, expected: CLIProxyAccountIdentity?,
                        proxy: String) throws -> Self {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? Object,
              object["disabled"] as? Bool != true else { throw Failure.target }
        let nested = (object["tokens"] ?? object["token"]) as? Object
        let type = (object["type"] as? String)?.lowercased()
        guard type == provider || (provider == "claude" && type == "anthropic")
            || (provider == "gemini" && type == "gemini-cli") else { throw Failure.target }
        if let expected, (try? CLIProxyAccountIdentity.parse(data: data, providerHint: provider))?.key != expected.key {
            throw Failure.target
        }
        guard let key = (object["access_token"] ?? nested?["access_token"]) as? String,
              !key.isEmpty else { throw Failure.credential }
        let route = (object["proxy_url"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? proxy
        // OAuth 令牌只允许发往该提供商的固定域名。
        switch provider {
        case "codex":
            var headers = ["originator": "codex-tui"]
            if let id = (object["account_id"] ?? nested?["account_id"]) as? String ?? expected?.accountID {
                headers["ChatGPT-Account-Id"] = id
            }
            return Self(url: URL(string: "https://chatgpt.com/backend-api/codex/responses")!,
                        format: .responses, key: key, headers: headers, proxy: route)
        case "claude":
            return Self(url: URL(string: "https://api.anthropic.com/v1/messages")!, format: .messages,
                        key: key, headers: ["anthropic-beta": "oauth-2025-04-20"], proxy: route)
        case "gemini", "gemini-cli", "antigravity":
            guard let project = object["project_id"] as? String, !project.isEmpty, !project.contains(",")
            else { throw Failure.target }
            return Self(url: URL(string: "https://cloudcode-pa.googleapis.com/v1internal:streamGenerateContent?alt=sse")!,
                        format: .google, key: key, proxy: route, project: project)
        case "xai":
            return Self(url: URL(string: "https://api.x.ai/v1/responses")!, format: .responses, key: key, proxy: route)
        case "kimi":
            return Self(url: URL(string: "https://api.kimi.com/coding/v1/chat/completions")!, format: .chat, key: key, proxy: route)
        default: throw Failure.target
        }
    }

    func request(model: String, prompt: String) throws -> URLRequest {
        guard !key.isEmpty else { throw Failure.credential }
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.httpMethod = "POST"
        for (name, value) in headers where !["host", "authorization", "x-api-key", "content-length"].contains(name.lowercased()) {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if format == .messages && headers["anthropic-beta"] == nil && url.host == "api.anthropic.com" {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
        } else {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        let route = aliases.first { !$0.alias.isEmpty && $0.alias == model }?.name ?? model
        var body: Object = ["model": route, "stream": true]
        switch format {
        case .responses:
            body["input"] = [["role": "user", "type": "message", "content": [["type": "input_text", "text": prompt]]]]
            body["instructions"] = "Reply briefly."
            body["store"] = false
            body["include"] = ["reasoning.encrypted_content"]
        case .messages, .chat:
            if format == .messages {
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
                body["max_tokens"] = 64
            }
            body["messages"] = [["role": "user", "content": prompt]]
        case .google:
            body = ["model": route, "project": project ?? "", "request": [
                "contents": [["role": "user", "parts": [["text": prompt]]]]
            ]]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    struct Decoder {
        let format: Format
        private(set) var finished = false
        private(set) var hasText = false

        init(_ format: Format) { self.format = format }

        mutating func consume(_ line: String) throws -> String? {
            if line.hasPrefix("event: error") { throw Failure.upstream }
            guard line.hasPrefix("data:") else { return nil }
            let data = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if data.isEmpty { return nil }
            if data == "[DONE]" {
                guard format == .chat else { throw Failure.interrupted }
                finished = true
                return nil
            }
            guard let json = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? Object else {
                throw Failure.invalid
            }
            let type = json["type"] as? String ?? ""
            if (json["error"] != nil && !(json["error"] is NSNull))
                || ["error", "response.failed", "response.incomplete", "response.cancelled"].contains(type) {
                throw Failure.upstream
            }
            var text: String?
            switch format {
            case .responses:
                if type == "response.output_text.delta" { text = json["delta"] as? String }
                if type == "response.completed" { finished = true }
            case .messages:
                if type == "content_block_delta", let delta = json["delta"] as? Object,
                   delta["type"] as? String == "text_delta" { text = delta["text"] as? String }
                if type == "message_stop" { finished = true }
            case .chat:
                let first = (json["choices"] as? [Object])?.first
                text = (first?["delta"] as? Object)?["content"] as? String
                if let reason = first?["finish_reason"] as? String, !reason.isEmpty {
                    guard reason == "stop" else { throw Failure.interrupted }
                    finished = true
                }
            case .google:
                let root = json["response"] as? Object ?? json
                let first = (root["candidates"] as? [Object])?.first
                let parts = (first?["content"] as? Object)?["parts"] as? [Object]
                text = parts?.compactMap { $0["thought"] as? Bool == true ? nil : $0["text"] as? String }.joined()
                if let reason = first?["finishReason"] as? String {
                    guard reason == "STOP" else { throw Failure.interrupted }
                    finished = true
                }
            }
            guard let text, !text.isEmpty else { return nil }
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { hasText = true }
            return text
        }

        func validate() throws {
            guard finished else { throw Failure.interrupted }
            guard hasText else { throw Failure.empty }
        }
    }

    enum Result { case complete, preview }

    @discardableResult
    func run(model: String, prompt: String, onText: @Sendable (String) async -> Void) async throws -> Result {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 90
        config.httpShouldSetCookies = false
        config.urlCache = nil
        if proxy == "direct" || proxy == "none" {
            config.connectionProxyDictionary = [:]
        } else if !proxy.isEmpty {
            guard let url = URL(string: proxy), let host = url.host, let port = url.port,
                  url.user == nil, url.password == nil else { throw Failure.proxy }
            switch url.scheme?.lowercased() {
            case "http":
                config.connectionProxyDictionary = ["HTTPEnable": 1, "HTTPProxy": host, "HTTPPort": port,
                                                    "HTTPSEnable": 1, "HTTPSProxy": host, "HTTPSPort": port]
            case "socks5", "socks5h":
                config.connectionProxyDictionary = ["SOCKSEnable": 1, "SOCKSProxy": host, "SOCKSPort": port]
            default: throw Failure.proxy
            }
        }
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request(model: model, prompt: prompt), delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse else { throw Failure.invalid }
        guard (200..<300).contains(http.statusCode) else { throw Failure.http(http.statusCode) }
        // Codex 有时省略 Content-Type。按事件内容和结束标志确认，不因缺失响应头误判。
        if http.mimeType == "application/json" || http.mimeType == "text/html" { throw Failure.invalid }
        var decoder = Decoder(format)
        return try await withTaskCancellationHandler {
            // 只验证模型能否返回正文，避免一条测试变成长对话。
            var remaining = 80
            for try await line in bytes.lines {
                try Task.checkCancellation()
                if let text = try decoder.consume(line) {
                    let part = String(text.prefix(remaining))
                    await onText(part)
                    remaining -= part.count
                    if remaining == 0 {
                        guard decoder.hasText else { throw Failure.empty }
                        return .preview
                    }
                }
                if decoder.finished { break }
            }
            try Task.checkCancellation()
            try decoder.validate()
            return .complete
        } onCancel: {
            session.invalidateAndCancel()
        }
    }

    private nonisolated final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
