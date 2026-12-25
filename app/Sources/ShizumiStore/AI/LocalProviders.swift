import Foundation
import ShizumiCore
import ShizumiLocalization

/// The local model servers the assistant speaks to. Both run on this machine by default; another host
/// is refused unless the person allowed it in Settings.
enum LocalEndpoint {
    static func url(_ config: AssistantConfig, path: String) throws(ProviderError) -> URL {
        guard config.allowsNonLoopbackHost || AssistantConfig.isLoopback(config.localHost) else {
            throw .notLoopback(config.localHost)
        }
        guard let base = URL(string: config.localHost), base.scheme == "http" || base.scheme == "https" else {
            throw .unavailable(L("Endereço inválido: {1}", config.localHost))
        }
        return base.appending(path: path)
    }

    /// Asks the server for its models and checks the chosen one is among them.
    static func availability(
        _ config: AssistantConfig, path: String, names: @escaping @Sendable (JSONValue) -> [String], session: URLSession
    ) async -> ProviderAvailability {
        guard !config.localModel.isEmpty else { return .unavailable(L("Nenhum modelo local escolhido.")) }
        let url: URL
        do { url = try Self.url(config, path: path) } catch { return .unavailable(describe(error)) }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "GET"
        guard let (data, response) = try? await session.data(for: request),
            (response as? HTTPURLResponse)?.statusCode == 200
        else { return .unavailable(L("O servidor local não respondeu em {1}.", config.localHost)) }
        let available = JSONValue(text: String(decoding: data, as: UTF8.self)).map(names) ?? []
        return available.contains(config.localModel)
            ? .available : .unavailable(L("O modelo {1} não está instalado no servidor local.", config.localModel))
    }

    static func describe(_ error: any Error) -> String {
        switch error as? ProviderError {
        case .notLoopback(let host): L("{1} não é este computador. Permita outro endereço em Configurações.", host)
        case .unavailable(let why): why
        default: error.localizedDescription
        }
    }

    /// The tools in the "function" shape both local servers accept.
    static func tools(_ specs: [ToolSpec]) -> JSONValue {
        .array(
            specs.map { spec in
                [
                    "type": "function",
                    "function": [
                        "name": .string(spec.name), "description": .string(spec.summary), "parameters": spec.schema,
                    ],
                ]
            })
    }

    static func finish(_ reason: String?, hadCalls: Bool) -> ModelFinish.Reason {
        switch reason {
        case "length": .length
        case "tool_calls": .toolUse
        default: hadCalls ? .toolUse : .stop
        }
    }
}

/// Ollama's own chat API: one JSON document per line, tool arguments already parsed.
public struct OllamaProvider: ModelProvider {
    public let descriptor: ProviderDescriptor
    private let config: AssistantConfig
    private let session: URLSession

    public init(config: AssistantConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
        descriptor = ProviderDescriptor(
            id: "ollama", kind: .ollama, model: config.localModel,
            isCloud: !AssistantConfig.isLoopback(config.localHost), capabilities: ProviderCapabilities())
    }

    public func availability() async -> ProviderAvailability {
        await LocalEndpoint.availability(
            config, path: "api/tags",
            names: { $0["models"]?.array?.compactMap { $0["name"]?.string } ?? [] }, session: session)
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        let session = session
        let body = Self.body(request, model: config.localModel)
        let url: URL
        do { url = try LocalEndpoint.url(config, path: "api/chat") } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var calls = 0
                    let lines = HTTPStreaming.lines(HTTPStreaming.post(url, body: body, headers: [:]), session: session)
                    for try await line in lines where !line.isEmpty {
                        guard let event = JSONValue(text: line) else { throw ProviderError.malformedStream(line) }
                        if let message = event["error"]?.string {
                            throw ProviderError.http(status: 0, message: message)
                        }
                        if let text = event["message"]?["content"]?.string, !text.isEmpty {
                            continuation.yield(.text(text))
                        }
                        for (index, call) in (event["message"]?["tool_calls"]?.array ?? []).enumerated() {
                            calls += 1
                            let function = call["function"]
                            continuation.yield(
                                .toolCall(
                                    ToolCall(
                                        id: call["id"]?.string ?? "call-\(calls)-\(index)",
                                        name: function?["name"]?.string ?? "",
                                        // Some models send the arguments as a JSON string instead of an object.
                                        arguments: function?["arguments"].flatMap {
                                            $0.string.flatMap(JSONValue.init(text:)) ?? $0
                                        }
                                    )))
                        }
                        if event["done"]?.bool == true {
                            continuation.yield(
                                .finished(
                                    ModelFinish(
                                        reason: LocalEndpoint.finish(event["done_reason"]?.string, hadCalls: calls > 0),
                                        inputTokens: event["prompt_eval_count"]?.int,
                                        outputTokens: event["eval_count"]?.int)))
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func body(_ request: ModelRequest, model: String) -> JSONValue {
        var messages: [JSONValue] = [["role": "system", "content": .string(request.system)]]
        for message in request.messages {
            switch message.role {
            case .user: messages.append(["role": "user", "content": .string(message.text)])
            case .assistant:
                var entry: [String: JSONValue] = ["role": "assistant", "content": .string(message.text)]
                if !message.toolCalls.isEmpty {
                    entry["tool_calls"] = .array(
                        message.toolCalls.map {
                            ["function": ["name": .string($0.name), "arguments": $0.arguments ?? .object([:])]]
                        })
                }
                messages.append(.object(entry))
            case .tool: messages.append(["role": "tool", "content": .string(message.text)])
            }
        }
        var body: [String: JSONValue] = [
            "model": .string(model), "stream": true, "messages": .array(messages),
            "options": ["num_predict": .number(Double(request.maxOutputTokens))],
        ]
        if !request.tools.isEmpty { body["tools"] = LocalEndpoint.tools(request.tools) }
        return .object(body)
    }
}

/// LM Studio's OpenAI-compatible chat API: server-sent events, tool arguments streamed as text fragments.
public struct LMStudioProvider: ModelProvider {
    public let descriptor: ProviderDescriptor
    private let config: AssistantConfig
    private let session: URLSession

    public init(config: AssistantConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
        descriptor = ProviderDescriptor(
            id: "lmstudio", kind: .lmStudio, model: config.localModel,
            isCloud: !AssistantConfig.isLoopback(config.localHost), capabilities: ProviderCapabilities())
    }

    public func availability() async -> ProviderAvailability {
        await LocalEndpoint.availability(
            config, path: "v1/models", names: { $0["data"]?.array?.compactMap { $0["id"]?.string } ?? [] },
            session: session)
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        let session = session
        let body = Self.body(request, model: config.localModel)
        let url: URL
        do { url = try LocalEndpoint.url(config, path: "v1/chat/completions") } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    // Tool calls arrive in pieces keyed by index; they are complete only at the end.
                    var pending: [Int: (id: String, name: String, arguments: String)] = [:]
                    var reason: String?
                    var usage: JSONValue?
                    let events = HTTPStreaming.events(
                        HTTPStreaming.post(url, body: body, headers: [:]), session: session)
                    for try await data in events where data != "[DONE]" {
                        guard let event = JSONValue(text: data) else { throw ProviderError.malformedStream(data) }
                        if let message = event["error"]?["message"]?.string {
                            throw ProviderError.http(status: 0, message: message)
                        }
                        if let value = event["usage"], value != .null { usage = value }
                        guard let choice = event["choices"]?.array?.first else { continue }
                        if let text = choice["delta"]?["content"]?.string, !text.isEmpty {
                            continuation.yield(.text(text))
                        }
                        for call in choice["delta"]?["tool_calls"]?.array ?? [] {
                            let index = call["index"]?.int ?? 0
                            var entry = pending[index] ?? ("call-\(index)", "", "")
                            if let id = call["id"]?.string { entry.id = id }
                            if let name = call["function"]?["name"]?.string { entry.name += name }
                            if let piece = call["function"]?["arguments"]?.string { entry.arguments += piece }
                            pending[index] = entry
                        }
                        if let finish = choice["finish_reason"]?.string { reason = finish }
                    }
                    for index in pending.keys.sorted() {
                        guard let call = pending[index] else { continue }
                        continuation.yield(
                            .toolCall(
                                ToolCall(
                                    id: call.id, name: call.name,
                                    arguments: call.arguments.isEmpty ? .object([:]) : JSONValue(text: call.arguments)))
                        )
                    }
                    continuation.yield(
                        .finished(
                            ModelFinish(
                                reason: LocalEndpoint.finish(reason, hadCalls: !pending.isEmpty),
                                inputTokens: usage?["prompt_tokens"]?.int,
                                outputTokens: usage?["completion_tokens"]?.int)))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func body(_ request: ModelRequest, model: String) -> JSONValue {
        var messages: [JSONValue] = [["role": "system", "content": .string(request.system)]]
        for message in request.messages {
            switch message.role {
            case .user: messages.append(["role": "user", "content": .string(message.text)])
            case .assistant:
                var entry: [String: JSONValue] = ["role": "assistant", "content": .string(message.text)]
                if !message.toolCalls.isEmpty {
                    entry["tool_calls"] = .array(
                        message.toolCalls.map {
                            [
                                "id": .string($0.id), "type": "function",
                                "function": [
                                    "name": .string($0.name), "arguments": .string(($0.arguments ?? .object([:])).text),
                                ],
                            ]
                        })
                }
                messages.append(.object(entry))
            case .tool:
                messages.append(
                    [
                        "role": "tool", "tool_call_id": .string(message.toolCallID ?? ""),
                        "content": .string(message.text),
                    ])
            }
        }
        var body: [String: JSONValue] = [
            "model": .string(model), "stream": true, "messages": .array(messages),
            "max_tokens": .number(Double(request.maxOutputTokens)),
            "stream_options": ["include_usage": true],
        ]
        if !request.tools.isEmpty { body["tools"] = LocalEndpoint.tools(request.tools) }
        return .object(body)
    }
}
