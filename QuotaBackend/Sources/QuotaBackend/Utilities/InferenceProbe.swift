import Foundation

/// 非流式文本探测只认可对应协议中的可见输出，拒绝空响应、错误信封及仅有推理内容的响应。
public enum InferenceProbe {
    public enum Format { case messages, responses, chat }
    public enum Failure: Equatable { case invalid, upstream, empty, truncated }

    public static func failure(_ data: Data, format: Format) -> Failure? {
        typealias Object = [String: Any]
        guard let json = try? JSONSerialization.jsonObject(with: data) as? Object else { return .invalid }
        if let error = json["error"], !(error is NSNull) { return .upstream }
        if ["failed", "cancelled", "error"].contains(json["status"] as? String ?? "") { return .upstream }

        func visible(_ value: Any?) -> Bool {
            guard let text = value as? String else { return false }
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        func hasText(_ parts: Any?, type: String) -> Bool {
            (parts as? [Object] ?? []).contains { $0["type"] as? String == type && visible($0["text"]) }
        }
        switch format {
        case .messages:
            guard let parts = json["content"] as? [Object] else { return .invalid }
            if hasText(parts, type: "text") { return nil }
            return json["stop_reason"] as? String == "max_tokens" ? .truncated : .empty
        case .responses:
            if visible(json["output_text"]) { return nil }
            guard let output = json["output"] as? [Object] else { return .invalid }
            if output.contains(where: { item in
                item["type"] as? String == "message" && item["role"] as? String != "user"
                    && hasText(item["content"], type: "output_text")
            }) { return nil }
            let details = json["incomplete_details"] as? Object
            return details?["reason"] as? String == "max_output_tokens" ? .truncated : .empty
        case .chat:
            guard let choices = json["choices"] as? [Object] else { return .invalid }
            for choice in choices {
                let message = choice["message"] as? Object
                if visible(message?["content"]) || hasText(message?["content"], type: "text") { return nil }
            }
            return choices.contains { $0["finish_reason"] as? String == "length" } ? .truncated : .empty
        }
    }
}
