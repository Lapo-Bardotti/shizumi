import Foundation
import ShizumiCore
import Synchronization
import Testing

@testable import ShizumiStore

/// Answers every request of a session with a canned body and keeps what was asked. Nothing leaves the machine.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Reply: Sendable {
        var status = 200
        var body: String
    }

    static let replies = Mutex<[String: Reply]>([:])
    static let requests = Mutex<[URLRequest]>([])

    static func session(_ replies: [String: Reply]) -> URLSession {
        Self.replies.withLock { $0 = replies }
        Self.requests.withLock { $0 = [] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return URLSession(configuration: configuration)
    }

    /// The body of the last request, as JSON.
    static var lastBody: JSONValue? {
        requests.withLock { $0.last }.flatMap { request in
            (request.httpBody ?? request.httpBodyStream.map(read)).flatMap {
                JSONValue(text: String(decoding: $0, as: UTF8.self))
            }
        }
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.withLock { $0.append(request) }
        let path = request.url?.path() ?? ""
        let reply = Self.replies.withLock { $0[path] } ?? Reply(status: 404, body: "")
        let response = HTTPURLResponse(
            url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("Provider adapters", .serialized)
struct ProviderAdapterTests {
    let tool = ToolSpec(
        "consultar_tarefa", "Lê uma tarefa", kind: .read,
        schema: Schema.object(["numero": Schema.integer("Número")], required: ["numero"]))

    func request(_ messages: [ModelMessage] = [.init(role: .user, text: "Oi")]) -> ModelRequest {
        ModelRequest(system: "Sistema", messages: messages, tools: [tool], maxOutputTokens: 1000)
    }

    func collect(_ stream: AsyncThrowingStream<ModelEvent, any Error>) async throws -> [ModelEvent] {
        var events: [ModelEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }

    // MARK: Local

    @Test("a local endpoint on another machine is refused unless the person allowed it")
    func loopbackOnly() async throws {
        var config = AssistantConfig(localHost: "http://192.168.0.10:11434", localModel: "m")
        let refused = OllamaProvider(config: config, session: StubProtocol.session([:]))
        #expect(await refused.availability() != .available)
        await #expect(throws: ProviderError.notLoopback("http://192.168.0.10:11434")) {
            _ = try await collect(refused.stream(request()))
        }
        #expect(StubProtocol.requests.withLock { $0.isEmpty })
        config.allowsNonLoopbackHost = true
        #expect(OllamaProvider(config: config).descriptor.isCloud)
    }

    @Test("Ollama: models are listed, text and tool calls stream, and the counts come back")
    func ollama() async throws {
        let config = AssistantConfig(localHost: "http://127.0.0.1:11434", localModel: "qwen:1b")
        let lines = [
            #"{"message":{"role":"assistant","content":"Vou "},"done":false}"#,
            #"{"message":{"role":"assistant","content":"ver."},"done":false}"#,
            #"{"message":{"role":"assistant","content":"","tool_calls":[{"id":"c1","function":{"name":"consultar_tarefa","arguments":{"numero":3}}}]},"done":true,"done_reason":"stop","prompt_eval_count":274,"eval_count":30}"#,
        ]
        let session = StubProtocol.session([
            "/api/tags": .init(body: #"{"models":[{"name":"qwen:1b"}]}"#),
            "/api/chat": .init(body: lines.joined(separator: "\n")),
        ])
        let provider = OllamaProvider(config: config, session: session)
        #expect(await provider.availability() == .available)
        let events = try await collect(provider.stream(request()))
        let expected: [ModelEvent] = [
            .text("Vou "), .text("ver."),
            .toolCall(ToolCall(id: "c1", name: "consultar_tarefa", arguments: ["numero": 3])),
            .finished(ModelFinish(reason: .toolUse, inputTokens: 274, outputTokens: 30)),
        ]
        #expect(events == expected)
        let body = try #require(StubProtocol.lastBody)
        #expect(body["model"]?.string == "qwen:1b")
        #expect(body["messages"]?.array?.first?["role"]?.string == "system")
        #expect(body["tools"]?.array?.first?["function"]?["name"]?.string == "consultar_tarefa")
    }

    @Test("Ollama: a model that is not installed is reported by name")
    func ollamaMissingModel() async {
        let config = AssistantConfig(localModel: "ausente")
        let session = StubProtocol.session(["/api/tags": .init(body: #"{"models":[{"name":"outro"}]}"#)])
        #expect(
            await OllamaProvider(config: config, session: session).availability()
                == .unavailable("O modelo ausente não está instalado no servidor local."))
    }

    @Test("LM Studio: tool arguments sent in pieces are joined, and invalid JSON stays invalid")
    func lmStudio() async throws {
        let config = AssistantConfig(localKind: .lmStudio, localHost: "http://127.0.0.1:1234", localModel: "m")
        let events = [
            #"{"choices":[{"delta":{"content":"Ok"}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"consultar_tarefa","arguments":"{\"num"}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"ero\":7}"}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":1,"id":"b","function":{"name":"consultar_tarefa","arguments":"{nada"}}]}}]}"#,
            #"{"choices":[{"delta":{},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":10,"completion_tokens":5}}"#,
            "[DONE]",
        ]
        let session = StubProtocol.session([
            "/v1/chat/completions": .init(body: events.map { "data: \($0)\n\n" }.joined())
        ])
        let output = try await collect(LMStudioProvider(config: config, session: session).stream(request()))
        let expected: [ModelEvent] = [
            .text("Ok"),
            .toolCall(ToolCall(id: "a", name: "consultar_tarefa", arguments: ["numero": 7])),
            .toolCall(ToolCall(id: "b", name: "consultar_tarefa", arguments: nil)),
            .finished(ModelFinish(reason: .toolUse, inputTokens: 10, outputTokens: 5)),
        ]
        #expect(output == expected)
    }

    @Test("an HTTP error carries the provider's message and never the request")
    func httpError() async {
        let config = AssistantConfig(localModel: "m")
        let session = StubProtocol.session(["/api/chat": .init(status: 500, body: #"{"error":"model crashed"}"#)])
        await #expect(throws: ProviderError.http(status: 500, message: "model crashed")) {
            _ = try await collect(OllamaProvider(config: config, session: session).stream(request()))
        }
    }

    // MARK: Remote

    @Test("remote: without a key nothing is sent and the provider says why")
    func remoteNeedsKey() async {
        let session = StubProtocol.session([:])
        let provider = RemoteProvider(model: "claude-opus-5-5", secrets: MemorySecretStore(), session: session)
        #expect(await provider.availability() == .unavailable("Nenhuma chave do provedor remoto guardada."))
        await #expect(throws: ProviderError.missingCredential) {
            _ = try await collect(provider.stream(request()))
        }
        #expect(StubProtocol.requests.withLock { $0.isEmpty })
    }

    static let remoteStream = [
        #"{"type":"message_start","message":{"usage":{"input_tokens":120}}}"#,
        #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
        #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"Preciso ler."}}"#,
        #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig=="}}"#,
        #"{"type":"content_block_stop","index":0}"#,
        #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
        #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Vou ler a tarefa."}}"#,
        #"{"type":"content_block_stop","index":1}"#,
        #"{"type":"content_block_start","index":2,"content_block":{"type":"tool_use","id":"toolu_1","name":"consultar_tarefa","input":{}}}"#,
        #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\"numero\""}}"#,
        #"{"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":": 4}"}}"#,
        #"{"type":"content_block_stop","index":2}"#,
        #"{"type":"message_delta","delta":{"stop_reason":"tool_use"},"usage":{"output_tokens":42}}"#,
        #"{"type":"message_stop"}"#,
    ]

    @Test("remote: thinking, text and a tool call stream; the turn's blocks are kept to be sent back unchanged")
    func remoteStream() async throws {
        let session = StubProtocol.session([
            "/v1/messages": .init(body: Self.remoteStream.map { "event: x\ndata: \($0)\n\n" }.joined())
        ])
        let provider = RemoteProvider(
            model: "claude-opus-5-5", secrets: MemorySecretStore([SecretName.remoteAPIKey: "chave"]), session: session)
        let events = try await collect(provider.stream(request()))
        #expect(events.first == .text("Vou ler a tarefa."))
        #expect(
            events.dropFirst().first
                == .toolCall(ToolCall(id: "toolu_1", name: "consultar_tarefa", arguments: ["numero": 4])))
        guard case .finished(let finish) = try #require(events.last) else {
            Issue.record("no finish")
            return
        }
        #expect(finish.reason == .toolUse && finish.inputTokens == 120 && finish.outputTokens == 42)
        let blocks = try #require(finish.providerState.flatMap(JSONValue.init(text:))?.array)
        let kinds: [String] = blocks.compactMap { $0["type"]?.string }
        #expect(kinds == ["thinking", "text", "tool_use"])
        #expect(blocks[0]["signature"]?.string == "sig==" && blocks[0]["thinking"]?.string == "Preciso ler.")

        // The request: key in its header, version, the fallback opt-in, tools streamed eagerly.
        let sent = try #require(StubProtocol.requests.withLock { $0.last })
        #expect(sent.value(forHTTPHeaderField: "x-api-key") == "chave")
        #expect(sent.value(forHTTPHeaderField: "anthropic-version") == RemoteProvider.apiVersion)
        #expect(sent.value(forHTTPHeaderField: "anthropic-beta") == RemoteProvider.fallbackBeta)
        let body = try #require(StubProtocol.lastBody)
        #expect(body["model"]?.string == "claude-opus-5-5" && body["stream"]?.bool == true)
        #expect(body["tools"]?.array?.first?["eager_input_streaming"]?.bool == true)
        #expect(body["thinking"] == nil)

        // The next request of the run replays the assistant turn as it came, then one message with the results.
        let replay = RemoteProvider.body(
            request([
                .init(role: .user, text: "Oi"),
                .init(
                    role: .assistant, text: "Vou ler a tarefa.",
                    toolCalls: [ToolCall(id: "toolu_1", name: "consultar_tarefa", arguments: ["numero": 4])],
                    providerState: finish.providerState),
                .init(role: .tool, text: "Tarefa 4", toolCallID: "toolu_1"),
                .init(role: .tool, text: "erro", toolCallID: "toolu_2", isError: true),
            ]), model: "claude-opus-5-5")
        let messages = try #require(replay["messages"]?.array)
        let roles: [String] = messages.compactMap { $0["role"]?.string }
        #expect(roles == ["user", "assistant", "user"])
        #expect(messages[1]["content"] == .array(blocks))
        let results: [String] = messages[2]["content"]?.array?.compactMap { $0["tool_use_id"]?.string } ?? []
        #expect(results == ["toolu_1", "toolu_2"])
        #expect(messages[2]["content"]?.array?.last?["is_error"]?.bool == true)
    }

    @Test("remote: secrets in the instructions, the question and a tool result are masked before the request is built")
    func remoteMasksSecrets() throws {
        // Made-up values in the shape of real ones, built here so no literal token sits in the repository.
        let token = "ghp_" + String(repeating: "x", count: 36)
        let body = RemoteProvider.body(
            ModelRequest(
                system: "Sistema com senha: hunter2-falsa",
                messages: [
                    .init(role: .user, text: "Use o token \(token)"),
                    .init(role: .tool, text: #"{"text": "password=abc123-falso"}"#, toolCallID: "t1"),
                ], tools: [tool], maxOutputTokens: 1000), model: "claude-opus-5-5")
        let sent = body.text
        #expect(!sent.contains(token) && !sent.contains("hunter2-falsa") && !sent.contains("abc123-falso"))
        #expect(sent.contains(SecretFilter.mask) && sent.contains("Use o token"))
    }

    @Test("remote: a turn cut by the limit or refused passes no tool call on")
    func remoteCutTurn() throws {
        for (reason, expected) in [("max_tokens", ModelFinish.Reason.length), ("refusal", .refusal)] {
            var reader = RemoteProvider.Reader()
            var events: [ModelEvent] = []
            for line in Self.remoteStream.dropLast(2) {
                events += try reader.read(try #require(JSONValue(text: line)))
            }
            events += try reader.read(["type": "message_delta", "delta": ["stop_reason": .string(reason)]])
            #expect(!events.contains { if case .toolCall = $0 { true } else { false } })
            guard case .finished(let finish) = events.last else {
                Issue.record("no finish")
                continue
            }
            #expect(finish.reason == expected)
        }
    }

    @Test("remote: an error event ends the stream with its message")
    func remoteErrorEvent() {
        var reader = RemoteProvider.Reader()
        #expect(throws: ProviderError.http(status: 0, message: "Overloaded")) {
            _ = try reader.read(["type": "error", "error": ["type": "overloaded_error", "message": "Overloaded"]])
        }
    }

    @Test(
        "remote: after a server-side fallback only the new attempt's calls run, and the echo drops the declined thinking"
    )
    func remoteFallback() throws {
        var reader = RemoteProvider.Reader()
        func start(_ index: Int, _ block: JSONValue) throws -> [ModelEvent] {
            try reader.read(["type": "content_block_start", "index": .number(Double(index)), "content_block": block])
        }
        _ = try reader.read([
            "type": "message_start", "message": ["model": "claude-opus-4-8", "usage": ["input_tokens": 10]],
        ])
        _ = try start(0, ["type": "text", "text": "Parcial"])
        _ = try start(1, ["type": "thinking", "thinking": "", "signature": "a=="])
        _ = try start(2, ["type": "tool_use", "id": "declined", "name": "listTasks", "input": .object([:])])
        _ = try start(
            3, ["type": "fallback", "from": ["model": "claude-opus-5-5"], "to": ["model": "claude-opus-4-8"]])
        _ = try start(4, ["type": "text", "text": "Retomando"])
        _ = try start(5, ["type": "tool_use", "id": "served", "name": "listTasks", "input": .object([:])])
        let events = try reader.read(["type": "message_delta", "delta": ["stop_reason": "tool_use"]])
        let calls: [String] = events.compactMap { if case .toolCall(let call) = $0 { call.id } else { nil } }
        #expect(calls == ["served"])
        guard case .finished(let finish) = events.last else {
            Issue.record("no finish")
            return
        }
        #expect(finish.servedModel == "claude-opus-4-8")
        let kinds: [String] = (JSONValue(text: finish.providerState ?? "")?.array ?? []).compactMap {
            $0["type"]?.string
        }
        #expect(kinds == ["text", "fallback", "text", "tool_use"])
    }
}
