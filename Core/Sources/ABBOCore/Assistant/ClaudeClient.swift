import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One content block in a model conversation.
public enum ContentBlock: Hashable, Sendable {
    case text(String)
    case toolUse(id: String, name: String, input: JSONValue)
    case toolResult(toolUseID: String, content: String, isError: Bool)
    /// A document or image for the model to read, base64-encoded.
    case document(mediaType: String, base64: String)
}

public struct ChatTurn: Hashable, Sendable {
    public enum Role: String, Sendable { case user, assistant }
    public var role: Role
    public var content: [ContentBlock]

    public init(role: Role, content: [ContentBlock]) {
        self.role = role
        self.content = content
    }
}

public struct ToolDefinition: Hashable, Sendable {
    public var name: String
    public var description: String
    public var inputSchema: JSONValue
}

public struct ModelResponse: Hashable, Sendable {
    public var content: [ContentBlock]
    public var stopReason: String?
    public var inputTokens: Int
    public var outputTokens: Int
    public var model: String
}

public enum AssistantError: Error, Equatable, Sendable {
    case notConfigured
    case network(String)
    case http(Int, String)
    case badResponse(String)
    case spendingCapReached
}

/// Anything that can answer a conversation turn. Tests use a scripted fake.
public protocol LanguageModel: Sendable {
    func respond(model: String, system: String, tools: [ToolDefinition], turns: [ChatTurn], maxTokens: Int) async throws -> ModelResponse
}

/// Minimal client for Anthropic's Messages API with tool use.
public struct ClaudeClient: LanguageModel {
    public var apiKey: String
    public var endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    public var session: URLSession = .shared

    public init(apiKey: String) {
        self.apiKey = apiKey
    }

    public func respond(model: String, system: String, tools: [ToolDefinition], turns: [ChatTurn], maxTokens: Int) async throws -> ModelResponse {
        guard !apiKey.isEmpty else { throw AssistantError.notConfigured }
        let body: JSONValue = .object([
            "model": .string(model),
            "max_tokens": .number(Double(maxTokens)),
            "system": .array([.object(["type": "text", "text": .string(system), "cache_control": ["type": "ephemeral"]])]),
            "tools": .array(tools.enumerated().map { index, tool in
                var entry: [String: JSONValue] = [
                    "name": .string(tool.name),
                    "description": .string(tool.description),
                    "input_schema": tool.inputSchema
                ]
                if index == tools.count - 1 { entry["cache_control"] = ["type": "ephemeral"] }
                return .object(entry)
            }),
            "messages": .array(turns.map(Self.encode))
        ])

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONEncoder().encode(body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw AssistantError.network(error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(JSONValue.self, from: data))?["error"]?["message"]?.string
            throw AssistantError.http(status, message ?? String(data: data, encoding: .utf8) ?? "")
        }
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw AssistantError.badResponse("Unreadable response")
        }
        return try Self.decode(json)
    }

    static func encode(_ turn: ChatTurn) -> JSONValue {
        .object([
            "role": .string(turn.role.rawValue),
            "content": .array(turn.content.map { block in
                switch block {
                case .text(let text):
                    return ["type": "text", "text": .string(text)]
                case .toolUse(let id, let name, let input):
                    return ["type": "tool_use", "id": .string(id), "name": .string(name), "input": input]
                case .toolResult(let id, let content, let isError):
                    return ["type": "tool_result", "tool_use_id": .string(id), "content": .string(content), "is_error": .bool(isError)]
                case .document(let mediaType, let base64):
                    let kind = mediaType.hasPrefix("image/") ? "image" : "document"
                    return ["type": .string(kind), "source": ["type": "base64", "media_type": .string(mediaType), "data": .string(base64)]]
                }
            })
        ])
    }

    static func decode(_ json: JSONValue) throws -> ModelResponse {
        guard let blocks = json["content"]?.array else { throw AssistantError.badResponse("No content") }
        let content: [ContentBlock] = blocks.compactMap { block in
            switch block["type"]?.string {
            case "text": return block["text"]?.string.map(ContentBlock.text)
            case "tool_use":
                guard let id = block["id"]?.string, let name = block["name"]?.string else { return nil }
                return .toolUse(id: id, name: name, input: block["input"] ?? .object([:]))
            default: return nil
            }
        }
        let usage = json["usage"]
        let input = (usage?["input_tokens"]?.int ?? 0) + (usage?["cache_creation_input_tokens"]?.int ?? 0)
            + (usage?["cache_read_input_tokens"]?.int ?? 0) / 10
        return ModelResponse(
            content: content,
            stopReason: json["stop_reason"]?.string,
            inputTokens: input,
            outputTokens: usage?["output_tokens"]?.int ?? 0,
            model: json["model"]?.string ?? ""
        )
    }
}

/// Approximate prices in USD per million tokens, used for the monthly spending cap.
public enum ModelPricing {
    public static func cost(model: String, inputTokens: Int, outputTokens: Int) -> Double {
        let (input, output): (Double, Double)
        if model.contains("haiku") { (input, output) = (0.10, 0.50) }
        else if model.contains("opus") { (input, output) = (4, 20) }
        else { (input, output) = (2, 10) }
        return Double(inputTokens) / 1_000_000 * input + Double(outputTokens) / 1_000_000 * output
    }
}
