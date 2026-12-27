import Foundation
import XCTest
@testable import QuotaBackend

/// 新模型在 Chat Completions 上拒收的参数：换一种写法重试，并且只在第一次多花一次请求。
final class UpstreamCompatibilityTests: XCTestCase {
    private typealias Body = [String: Any]
    private static let limitError = "Unsupported parameter: 'max_tokens' is not supported with this model. Use 'max_completion_tokens' instead."
    private static let toolError = "Function tools with reasoning_effort are not supported in /v1/chat/completions. Set reasoning_effort to 'none'."

    /// `reject` 返回报错文字，nil 表示接受。返回上游实际收到的请求体。
    private func exchange(
        model: String, api: OpenAIUpstreamAPI = .chatCompletions, temperature: Double? = nil,
        requests: [(streaming: Bool, tools: Bool, effort: String?)],
        reject: @escaping @Sendable ([String: Any]) -> String?
    ) async throws -> [Body] {
        let upstream = MockHTTPServer(port: try findFreePort()) { request in
            let body = try JSONSerialization.jsonObject(with: request.body) as! [String: Any]
            if let message = reject(body) {
                let error = try JSONSerialization.data(withJSONObject: ["error": ["message": message]])
                return MockHTTPResponse(status: 400, body: String(decoding: error, as: UTF8.self))
            }
            if body["stream"] as? Bool == true {
                return MockHTTPResponse(headers: ["Content-Type": "text/event-stream"], body: "data: [DONE]\n\n")
            }
            if api == .responses {
                return MockHTTPResponse(headers: ["Content-Type": "application/json"], body: #"{"id":"r","object":"response","created_at":0,"model":"m","status":"completed","output":[],"usage":{"input_tokens":1,"output_tokens":1,"total_tokens":2}}"#)
            }
            return MockHTTPResponse(headers: ["Content-Type": "application/json"], body: #"{"id":"c","object":"chat.completion","created":0,"model":"m","choices":[{"index":0,"message":{"role":"assistant","content":"OK"},"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}"#)
        }
        try await upstream.start()
        defer { upstream.stop() }
        let client = OpenAICompatibleClient(configuration: ClaudeProxyConfiguration(
            enabled: true, upstreamBaseURL: upstream.baseURL().absoluteString, openAIUpstreamAPI: api,
            upstreamAPIKey: "synthetic-test"))
        let tool = OpenAITool(function: OpenAIFunction(name: "read", description: nil, parameters: nil))
        for item in requests {
            if api == .responses {
                let request = OpenAIResponsesRequest(
                    model: model, input: [], temperature: temperature, maxOutputTokens: 32, stream: item.streaming,
                    reasoning: item.effort.map { .init(effort: $0) })
                if item.streaming { try await client.streamResponses(request: request) { _ in } }
                else { _ = try await client.sendResponses(request: request) }
                continue
            }
            let request = OpenAIChatCompletionRequest(
                model: model, messages: [OpenAIChatMessage(role: "user", content: .text("hello"))],
                temperature: temperature, maxTokens: 32,
                tools: item.tools ? [tool] : nil, reasoningEffort: item.effort)
            if item.streaming { try await client.streamCompletion(request: request) { _ in } }
            else { _ = try await client.sendChatCompletion(request: request) }
        }
        return try await upstream.recordedRequests().map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: $0.body) as? Body)
        }
    }

    func testKeepsTheLimitUnderItsNewNameAndRemembers() async throws {
        let sent = try await exchange(model: "gpt-5.5", requests: [(false, false, nil), (true, false, nil), (false, false, nil)]) {
            $0["max_tokens"] == nil ? nil : Self.limitError
        }
        XCTAssertEqual(sent.count, 4, "只有第一次多花一次请求")
        XCTAssertEqual(sent[0]["max_tokens"] as? Int, 32)
        for body in sent.dropFirst() {
            XCTAssertNil(body["max_tokens"])
            XCTAssertEqual(body["max_completion_tokens"] as? Int, 32)
        }
    }

    func testTurnsReasoningOffOnlyForToolRequestsAndRemembers() async throws {
        let sent = try await exchange(model: "vendor-model", requests: [(true, true, "high"), (false, true, nil), (false, false, "high")]) {
            $0["tools"] != nil && $0["reasoning_effort"] as? String != "none" ? Self.toolError : nil
        }
        XCTAssertEqual(sent.map { $0["reasoning_effort"] as? String }, ["high", "none", "none", "high"])
        XCTAssertEqual(sent.map { $0["max_tokens"] as? Int }, [32, 32, 32, 32], "旧字段仍可用的上游不受影响")
    }

    func testBothDifferencesInOneRequest() async throws {
        let sent = try await exchange(model: "vendor-model", requests: [(true, true, nil), (true, true, nil)]) {
            if $0["max_tokens"] != nil { return Self.limitError }
            return $0["reasoning_effort"] as? String == "none" ? nil : Self.toolError
        }
        XCTAssertEqual(sent.count, 4)
        XCTAssertEqual(sent.last?["max_completion_tokens"] as? Int, 32)
        XCTAssertEqual(sent.last?["reasoning_effort"] as? String, "none")
    }

    func testModelsThatMustReasonReportTheUpstreamAnswer() async throws {
        for model in [ProxyDefaultModels.OpenAI.big, "openai/\(ProxyDefaultModels.OpenAI.middle)"] {
            do {
                _ = try await exchange(model: model, requests: [(true, true, nil)]) { _ in Self.toolError }
                XCTFail("应当报错")
            } catch UpstreamError.httpError(_, let message, _) {
                XCTAssertTrue(message.contains("Function tools"), "关闭思考也不行，直接给用户看原话")
            }
        }
    }

    func testDropsRejectedSamplingOnBothAPIsAndRemembers() async throws {
        for api in OpenAIUpstreamAPI.allCases {
            let sent = try await exchange(
                model: "gpt-6.3-astra", api: api, temperature: 1,
                requests: [(true, false, "high"), (false, false, "high"), (true, false, "high")]
            ) { $0["temperature"] == nil ? nil : "Unsupported parameter: 'temperature' is not supported with this model." }
            XCTAssertEqual(sent.count, 4, api.rawValue)
            XCTAssertEqual(sent.filter { $0["temperature"] != nil }.count, 1, api.rawValue)
            XCTAssertTrue(sent.allSatisfy { $0[api == .responses ? "max_output_tokens" : "max_tokens"] as? Int == 32 }, api.rawValue)
        }
    }

    func testOfficialEndpointPrefersResponses() {
        XCTAssertEqual(OpenAIEndpoint.preferredAPI(for: "https://api.openai.com/v1"), .responses)
        XCTAssertEqual(OpenAIEndpoint.preferredAPI(for: "https://relay.example.com/v1"), .chatCompletions)
        XCTAssertEqual(OpenAIEndpoint.preferredAPI(for: ""), .chatCompletions)
    }

    func testDropsALimitThatIsTooSmallButNotForLaterRequests() async throws {
        let sent = try await exchange(model: "vendor-model", requests: [(false, false, nil), (false, false, nil)]) {
            $0["max_tokens"] == nil ? nil : "Could not finish the message because max_tokens or model output limit was reached."
        }
        XCTAssertEqual(sent.map { $0["max_tokens"] as? Int }, [32, nil, 32, nil])
    }

    func testOtherErrorsAreNotRetried() async throws {
        do {
            _ = try await exchange(model: "gpt-6-luna", requests: [(false, true, nil)]) { _ in "reasoning_effort: this tool is broken" }
            XCTFail("应当报错")
        } catch UpstreamError.httpError(let status, _, _) {
            XCTAssertEqual(status, 400)
        }
    }

    func testOnlyOpenAIsOwnHostIsOfficial() {
        XCTAssertTrue(OpenAIEndpoint.isOfficial(" https://API.openai.com/v1 "))
        for other in ["https://api.openai.com.example.com", "https://openrouter.ai/api/v1", "http://127.0.0.1:14420", ""] {
            XCTAssertFalse(OpenAIEndpoint.isOfficial(other), other)
        }
    }
}
