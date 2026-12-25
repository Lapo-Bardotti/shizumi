import Foundation
import ShizumiCore
import ShizumiLocalization

/// The Claude Messages API, streamed. Used only in cloud mode and only with a key from the keychain.
/// Every assistant turn is kept as the exact content blocks the API returned, thinking included,
/// and sent back unchanged on the next request of the same run.
public struct RemoteProvider: ModelProvider {
    public let descriptor: ProviderDescriptor
    private let model: String
    private let secrets: any SecretStore
    private let session: URLSession
    private let endpoint: URL

    static let apiVersion = "2026-10-21"
    /// On a policy decline the API re-runs the request on a fallback model it picks, in the same call.
    static let fallbackBeta = "server-side-fallback-2026-07-01"

    public init(
        model: String, secrets: any SecretStore, session: URLSession = .shared,
        endpoint: URL = URL(string: "https://api.anthropic.com/v1/messages")!
    ) {
        self.model = model
        self.secrets = secrets
        self.session = session
        self.endpoint = endpoint
        descriptor = ProviderDescriptor(
            id: "remote", kind: .remote, model: model, isCloud: true,
            // Prices of the default model, in dollars per million tokens; another model reports none.
            capabilities: ProviderCapabilities(
                contextTokens: 1_000_000, inputCostPerMTok: model == "claude-opus-5-5" ? 4 : nil,
                outputCostPerMTok: model == "claude-opus-5-5" ? 20 : nil))
    }

    /// No request is made to check: a key in the keychain is the only condition known in advance.
    public func availability() async -> ProviderAvailability {
        secrets.secret(named: SecretName.remoteAPIKey)?.isEmpty == false
            ? .available : .unavailable(L("Nenhuma chave do provedor remoto guardada."))
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        guard let key = secrets.secret(named: SecretName.remoteAPIKey), !key.isEmpty else {
            return AsyncThrowingStream { $0.finish(throwing: ProviderError.missingCredential) }
        }
        let http = HTTPStreaming.post(
            endpoint, body: Self.body(request, model: model),
            headers: ["x-api-key": key, "anthropic-version": Self.apiVersion, "anthropic-beta": Self.fallbackBeta])
        let session = session
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var reader = Reader()
                    for try await data in HTTPStreaming.events(http, session: session) {
                        guard let event = JSONValue(text: data) else { throw ProviderError.malformedStream(data) }
                        for output in try reader.read(event) { continuation.yield(output) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Turns the event stream into model events and keeps the turn's content blocks as they arrived.
    struct Reader {
        private var blocks: [Int: [String: JSONValue]] = [:]
        private var partialInput: [Int: String] = [:]
        private var inputTokens: Int?
        private var servedModel: String?

        mutating func read(_ event: JSONValue) throws -> [ModelEvent] {
            switch event["type"]?.string {
            case "message_start":
                inputTokens = event["message"]?["usage"]?["input_tokens"]?.int
                // After a server-side fallback this already names the model that answers.
                servedModel = event["message"]?["model"]?.string
            case "content_block_start":
                guard let index = event["index"]?.int, let block = event["content_block"]?.object else { break }
                blocks[index] = block
            case "content_block_delta":
                guard let index = event["index"]?.int, let delta = event["delta"] else { break }
                switch delta["type"]?.string {
                case "text_delta":
                    let text = delta["text"]?.string ?? ""
                    append(text, to: "text", of: index)
                    return text.isEmpty ? [] : [.text(text)]
                case "thinking_delta":
                    append(delta["thinking"]?.string ?? "", to: "thinking", of: index)
                case "signature_delta":
                    blocks[index]?["signature"] = delta["signature"]
                case "input_json_delta":
                    partialInput[index, default: ""] += delta["partial_json"]?.string ?? ""
                default: break
                }
            case "content_block_stop":
                // Tool input is parsed strictly once complete; text that is not JSON stays invalid output.
                guard let index = event["index"]?.int, let partial = partialInput[index] else { break }
                blocks[index]?["input"] = partial.isEmpty ? .object([:]) : JSONValue(text: partial) ?? .null
            case "message_delta":
                let reason = Self.reason(event["delta"]?["stop_reason"]?.string)
                let ordered = Self.afterFallback(blocks.keys.sorted().compactMap { blocks[$0] })
                // A turn cut by the output limit or by a refusal may hold half a tool call: none is passed on.
                // Neither is a call written before a fallback: that attempt was declined.
                let boundary = ordered.lastIndex { $0["type"]?.string == "fallback" } ?? -1
                let calls: [ModelEvent] =
                    reason == .toolUse
                    ? ordered.enumerated().filter { $0.offset > boundary && $0.element["type"]?.string == "tool_use" }
                        .map(\.element).map { block in
                            .toolCall(
                                ToolCall(
                                    id: block["id"]?.string ?? "", name: block["name"]?.string ?? "",
                                    arguments: block["input"].flatMap { $0 == .null ? nil : $0 }))
                        } : []
                return calls + [
                    .finished(
                        ModelFinish(
                            reason: reason, inputTokens: inputTokens,
                            outputTokens: event["usage"]?["output_tokens"]?.int,
                            providerState: JSONValue.array(ordered.map(JSONValue.object)).text,
                            servedModel: servedModel))
                ]
            case "error":
                throw ProviderError.http(
                    status: 0, message: event["error"]?["message"]?.string ?? L("Erro do provedor remoto."))
            default: break
            }
            return []
        }

        private mutating func append(_ piece: String, to field: String, of index: Int) {
            let current = blocks[index]?[field]?.string ?? ""
            blocks[index]?[field] = .string(current + piece)
        }

        /// What may be echoed back after a fallback: before the last `fallback` block only text and the
        /// fallback blocks themselves, which stay where they were; everything after it as it came.
        /// Thinking or tool use from the declined attempt would make the next request fail.
        static func afterFallback(_ blocks: [[String: JSONValue]]) -> [[String: JSONValue]] {
            guard let boundary = blocks.lastIndex(where: { $0["type"]?.string == "fallback" }) else { return blocks }
            return blocks.enumerated().compactMap { index, block in
                let type = block["type"]?.string
                return index >= boundary || type == "text" || type == "fallback" ? block : nil
            }
        }

        static func reason(_ value: String?) -> ModelFinish.Reason {
            switch value {
            case "tool_use": .toolUse
            case "max_tokens": .length
            case "refusal": .refusal
            default: .stop
            }
        }
    }

    /// The only door to a cloud model, so secrets are masked here for every caller: chat, summaries and the
    /// client reporter alike.
    static func body(_ request: ModelRequest, model: String) -> JSONValue {
        let request = SecretFilter.redact(request)
        var messages: [JSONValue] = []
        var results: [JSONValue] = []
        func flushResults() {
            guard !results.isEmpty else { return }
            // Every result of one turn goes back in a single user message.
            messages.append(["role": "user", "content": .array(results)])
            results = []
        }
        for message in request.messages {
            switch message.role {
            case .tool:
                results.append([
                    "type": "tool_result", "tool_use_id": .string(message.toolCallID ?? ""),
                    "content": .string(message.text), "is_error": .bool(message.isError),
                ])
            case .user:
                flushResults()
                messages.append(["role": "user", "content": .string(message.text)])
            case .assistant:
                flushResults()
                if let state = message.providerState.flatMap(JSONValue.init(text:)), state.array != nil {
                    messages.append(["role": "assistant", "content": state])
                } else {
                    var content: [JSONValue] =
                        message.text.isEmpty ? [] : [["type": "text", "text": .string(message.text)]]
                    content += message.toolCalls.map {
                        [
                            "type": "tool_use", "id": .string($0.id), "name": .string($0.name),
                            "input": $0.arguments ?? .object([:]),
                        ]
                    }
                    messages.append(["role": "assistant", "content": .array(content)])
                }
            }
        }
        flushResults()
        var body: [String: JSONValue] = [
            "model": .string(model), "max_tokens": .number(Double(request.maxOutputTokens)), "stream": true,
            "system": .string(request.system), "messages": .array(messages),
            // Effort is set rather than left to the model's default, so a model change does not move it.
            "output_config": ["effort": "medium"],
            "fallbacks": "default",
        ]
        if !request.tools.isEmpty {
            body["tools"] = .array(
                request.tools.map {
                    [
                        "name": .string($0.name), "description": .string($0.summary), "input_schema": $0.schema,
                        // Inputs stream as written; the runner validates them against the schema before use.
                        "eager_input_streaming": true,
                    ]
                })
        }
        return .object(body)
    }
}
