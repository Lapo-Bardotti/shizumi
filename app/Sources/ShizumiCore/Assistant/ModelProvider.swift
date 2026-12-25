import Foundation
import ShizumiLocalization
import Synchronization

/// What a provider can do. Nothing is assumed: the assistant asks and adapts.
public struct ProviderCapabilities: Equatable, Sendable {
    /// Size of the context window in tokens, when the provider says it.
    public var contextTokens: Int?
    public var streaming: Bool
    /// Tool calling. Without it the assistant answers but cannot read records or make proposals.
    public var tools: Bool
    public var structuredOutput: Bool
    /// US dollars per million tokens. Nil for a model that runs on this machine or an unknown price.
    public var inputCostPerMTok: Decimal?
    public var outputCostPerMTok: Decimal?

    public init(
        contextTokens: Int? = nil, streaming: Bool = true, tools: Bool = true, structuredOutput: Bool = true,
        inputCostPerMTok: Decimal? = nil, outputCostPerMTok: Decimal? = nil
    ) {
        self.contextTokens = contextTokens
        self.streaming = streaming
        self.tools = tools
        self.structuredOutput = structuredOutput
        self.inputCostPerMTok = inputCostPerMTok
        self.outputCostPerMTok = outputCostPerMTok
    }
}

public enum ProviderKind: String, Codable, Sendable, CaseIterable {
    case foundationModels, ollama, lmStudio, remote
    /// Plays a fixed script. Used by tests, snapshots and the click-through, never offered in Settings.
    case scripted
}

public struct ProviderDescriptor: Identifiable, Equatable, Sendable {
    public var id: String
    public var kind: ProviderKind
    public var model: String
    /// True when requests leave this machine. Decides which AI mode may use the provider.
    public var isCloud: Bool
    public var capabilities: ProviderCapabilities

    public init(id: String, kind: ProviderKind, model: String, isCloud: Bool, capabilities: ProviderCapabilities) {
        self.id = id
        self.kind = kind
        self.model = model
        self.isCloud = isCloud
        self.capabilities = capabilities
    }
}

public enum ProviderAvailability: Equatable, Sendable {
    case available
    /// Why not, in words for the person.
    case unavailable(String)
}

public struct ToolCall: Equatable, Sendable {
    public var id: String
    public var name: String
    /// Nil when the provider sent arguments that are not JSON: that is invalid output.
    public var arguments: JSONValue?

    public init(id: String, name: String, arguments: JSONValue?) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

public struct ModelMessage: Equatable, Sendable {
    public enum Role: String, Sendable {
        case user, assistant, tool
    }

    public var role: Role
    public var text: String
    public var toolCalls: [ToolCall]
    /// For a tool result: the call it answers.
    public var toolCallID: String?
    public var isError: Bool
    /// What the provider needs to see again unchanged on the next request of the same run
    /// (for the remote API, the content blocks of the turn, reasoning included).
    public var providerState: String?

    public init(
        role: Role, text: String, toolCalls: [ToolCall] = [], toolCallID: String? = nil, isError: Bool = false,
        providerState: String? = nil
    ) {
        self.role = role
        self.text = text
        self.toolCalls = toolCalls
        self.toolCallID = toolCallID
        self.isError = isError
        self.providerState = providerState
    }
}

public struct ModelRequest: Equatable, Sendable {
    public var system: String
    public var messages: [ModelMessage]
    public var tools: [ToolSpec]
    public var maxOutputTokens: Int

    public init(system: String, messages: [ModelMessage], tools: [ToolSpec], maxOutputTokens: Int) {
        self.system = system
        self.messages = messages
        self.tools = tools
        self.maxOutputTokens = maxOutputTokens
    }
}

public struct ModelFinish: Equatable, Sendable {
    public enum Reason: String, Sendable {
        case stop, toolUse, length, refusal
    }

    public var reason: Reason
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var providerState: String?
    /// The model that wrote the answer when the provider says so. A server-side fallback can make it
    /// differ from the model asked for, and the panel shows the one that answered.
    public var servedModel: String?

    public init(
        reason: Reason, inputTokens: Int? = nil, outputTokens: Int? = nil, providerState: String? = nil,
        servedModel: String? = nil
    ) {
        self.reason = reason
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.providerState = providerState
        self.servedModel = servedModel
    }
}

public enum ModelEvent: Equatable, Sendable {
    case text(String)
    case toolCall(ToolCall)
    case finished(ModelFinish)
}

public enum ProviderError: Error, Equatable, Sendable {
    /// A local endpoint must be on this machine unless the person allowed another host.
    case notLoopback(String)
    case missingCredential
    case http(status: Int, message: String)
    case malformedStream(String)
    case unavailable(String)
}

/// One model behind one contract. Adapters live outside the domain; the domain only talks to this.
public protocol ModelProvider: Sendable {
    var descriptor: ProviderDescriptor { get }
    func availability() async -> ProviderAvailability
    /// Cancelling the task that reads the stream stops the request.
    func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error>
}

/// Where the local model is and which remote model is allowed. Saved per workspace; no secret lives here.
public struct AssistantConfig: Equatable, Codable, Sendable {
    public var localKind: ProviderKind
    public var localHost: String
    public var localModel: String
    /// Off by default: a "local" endpoint on another machine is a choice the person makes knowingly.
    public var allowsNonLoopbackHost: Bool
    public var cloudModel: String
    /// Sending financial data to a remote model is its own consent, apart from choosing cloud mode.
    public var allowsFinanceInCloud: Bool

    public init(
        localKind: ProviderKind = .ollama, localHost: String = AssistantConfig.defaultHost(for: .ollama),
        localModel: String = "", allowsNonLoopbackHost: Bool = false, cloudModel: String = "claude-opus-5-5",
        allowsFinanceInCloud: Bool = false
    ) {
        self.localKind = localKind
        self.localHost = localHost
        self.localModel = localModel
        self.allowsNonLoopbackHost = allowsNonLoopbackHost
        self.cloudModel = cloudModel
        self.allowsFinanceInCloud = allowsFinanceInCloud
    }

    public static func defaultHost(for kind: ProviderKind) -> String {
        kind == .lmStudio ? "http://127.0.0.1:1234" : "http://127.0.0.1:11434"
    }

    /// True for 127.0.0.0/8, ::1 and localhost. Anything else leaves the machine.
    public static func isLoopback(_ host: String) -> Bool {
        guard let name = URL(string: host)?.host(percentEncoded: false)?.lowercased() else { return false }
        if name == "localhost" || name == "::1" { return true }
        // A dotted address, not a name that merely starts with 127.
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        return parts.count == 4 && !parts.contains(nil) && parts[0] == 127
    }
}

/// Which provider answers, or why none does. Local and cloud never stand in for each other.
public enum AssistantRoute: Equatable, Sendable {
    public enum Blocker: Equatable, Sendable {
        case paused
        /// Local mode with no local model configured or reachable.
        case localUnavailable(String)
        /// Cloud mode with no key or an unreachable service.
        case cloudUnavailable(String)
    }

    case off
    case ready(providerID: String)
    case unavailable(Blocker)

    /// - Parameter providers: in order of preference, each with its availability.
    public static func resolve(
        mode: AIMode, isPaused: Bool, providers: [(descriptor: ProviderDescriptor, availability: ProviderAvailability)]
    ) -> AssistantRoute {
        guard mode != .off else { return .off }
        guard !isPaused else { return .unavailable(.paused) }
        // Only providers of the chosen mode are considered: an unreachable local model never
        // sends the conversation to the cloud, and the reverse holds too.
        let eligible = providers.filter { $0.descriptor.isCloud == (mode == .cloud) }
        if let ready = eligible.first(where: { $0.availability == .available }) {
            return .ready(providerID: ready.descriptor.id)
        }
        let reason =
            eligible.compactMap { entry -> String? in
                if case .unavailable(let why) = entry.availability { why } else { nil }
            }.first
            ?? (mode == .cloud ? L("Nenhum provedor remoto configurado.") : L("Nenhum modelo local configurado."))
        return .unavailable(mode == .cloud ? .cloudUnavailable(reason) : .localUnavailable(reason))
    }
}

/// A provider that plays prepared turns. It stands in for a model wherever a real one must not be
/// called: tests, the evaluation set, snapshots and the click-through.
public final class ScriptedProvider: ModelProvider {
    public struct Turn: Sendable {
        public var chunks: [String]
        public var calls: [ToolCall]

        public init(_ chunks: [String] = [], calls: [ToolCall] = []) {
            self.chunks = chunks
            self.calls = calls
        }
    }

    public let descriptor: ProviderDescriptor
    private let state: Mutex<(turns: [Turn], requests: [ModelRequest])>
    private let status: ProviderAvailability
    /// Pause between chunks, so a cancel can land in the middle of an answer.
    private let pace: Duration

    public init(
        id: String = "scripted", turns: [Turn], isCloud: Bool = false, availability: ProviderAvailability = .available,
        capabilities: ProviderCapabilities = ProviderCapabilities(), pace: Duration = .zero
    ) {
        descriptor = ProviderDescriptor(
            id: id, kind: .scripted, model: "roteiro", isCloud: isCloud, capabilities: capabilities)
        state = Mutex((turns, []))
        status = availability
        self.pace = pace
    }

    /// Every request received, in order: what the assistant actually sent.
    public var requests: [ModelRequest] { state.withLock { $0.requests } }

    public func availability() async -> ProviderAvailability { status }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        let turn = state.withLock { state -> Turn in
            state.requests.append(request)
            return state.turns.isEmpty ? Turn() : state.turns.removeFirst()
        }
        let pace = pace
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for chunk in turn.chunks {
                        if pace > .zero { try await Task.sleep(for: pace) }
                        try Task.checkCancellation()
                        continuation.yield(.text(chunk))
                    }
                    for call in turn.calls { continuation.yield(.toolCall(call)) }
                    continuation.yield(.finished(ModelFinish(reason: turn.calls.isEmpty ? .stop : .toolUse)))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
