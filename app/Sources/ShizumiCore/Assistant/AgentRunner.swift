import Foundation
import ShizumiLocalization

/// What came back from running one tool call.
public struct ToolOutcome: Equatable, Sendable {
    /// JSON for the model. On error, the reason in words it can act on.
    public var text: String
    public var isError: Bool
    public var citations: [Citation]
    /// Set when the call produced a stored proposal.
    public var proposalID: AgentProposal.ID?

    public init(text: String, isError: Bool = false, citations: [Citation] = [], proposalID: AgentProposal.ID? = nil) {
        self.text = text
        self.isError = isError
        self.citations = citations
        self.proposalID = proposalID
    }

    public static func failure(_ message: String) -> ToolOutcome {
        ToolOutcome(text: JSONValue.object(["error": .string(message)]).text, isError: true)
    }
}

/// Runs tools on behalf of the model. The only place where the model's requests meet the records.
public protocol ToolHost: Sendable {
    /// `arguments` already passed the tool's schema.
    func run(tool: ToolSpec, arguments: JSONValue) async -> ToolOutcome
}

/// Limits of one run: rounds with the model, tool calls, repairs of invalid output, time.
public struct RunBudget: Equatable, Sendable {
    public var maxRounds: Int
    public var maxToolCalls: Int
    /// How many times invalid output is sent back for the model to fix.
    public var maxRepairs: Int
    public var maxOutputTokens: Int
    public var timeout: Duration

    public init(
        maxRounds: Int = 8, maxToolCalls: Int = 20, maxRepairs: Int = 1, maxOutputTokens: Int = 16_000,
        timeout: Duration = .seconds(180)
    ) {
        self.maxRounds = maxRounds
        self.maxToolCalls = maxToolCalls
        self.maxRepairs = maxRepairs
        self.maxOutputTokens = maxOutputTokens
        self.timeout = timeout
    }
}

public struct RunSummary: Equatable, Sendable {
    public enum Ending: String, Sendable {
        case completed
        /// Rounds, tool calls or time ran out. What was answered so far stays.
        case budgetExhausted
        /// The model kept sending output that fails validation. Nothing was changed.
        case invalidOutput
        /// The answer hit the provider's output limit.
        case truncated
        case refused
    }

    public var ending: Ending
    public var rounds: Int
    public var toolCalls: Int
    public var inputTokens: Int
    public var outputTokens: Int
    /// The last model that answered, when the provider names it.
    public var servedModel: String? = nil
}

public enum RunEvent: Equatable, Sendable {
    case text(String)
    case tool(name: String, outcome: ToolOutcome)
    case finished(RunSummary)
}

/// The agent loop: ask the model, validate what it asks for, run the tools, repeat within the budget.
/// One orchestrator and no standing process: it runs when asked and ends.
public enum AgentRunner {
    public static func run(
        system: String, history: [ModelMessage], tools: [ToolSpec], provider: any ModelProvider, host: any ToolHost,
        budget: RunBudget = RunBudget()
    ) -> AsyncThrowingStream<RunEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let summary = try await loop(
                        system: system, history: history, tools: tools, provider: provider, host: host, budget: budget
                    ) { continuation.yield($0) }
                    continuation.yield(.finished(summary))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func loop(
        system: String, history: [ModelMessage], tools: [ToolSpec], provider: any ModelProvider, host: any ToolHost,
        budget: RunBudget, emit: (RunEvent) -> Void
    ) async throws -> RunSummary {
        var messages = history
        var summary = RunSummary(ending: .completed, rounds: 0, toolCalls: 0, inputTokens: 0, outputTokens: 0)
        var repairs = 0
        let deadline = ContinuousClock.now + budget.timeout
        // A provider without tool calling gets none: the answer is text only.
        let offered = provider.descriptor.capabilities.tools ? tools : []

        while true {
            try Task.checkCancellation()
            guard summary.rounds < budget.maxRounds, ContinuousClock.now < deadline else {
                summary.ending = .budgetExhausted
                return summary
            }
            summary.rounds += 1

            var text = ""
            var calls: [ToolCall] = []
            var finish = ModelFinish(reason: .stop)
            let request = ModelRequest(
                system: system, messages: messages, tools: offered, maxOutputTokens: budget.maxOutputTokens)
            for try await event in provider.stream(request) {
                try Task.checkCancellation()
                switch event {
                case .text(let chunk):
                    text += chunk
                    emit(.text(chunk))
                case .toolCall(let call): calls.append(call)
                case .finished(let end): finish = end
                }
            }
            summary.inputTokens += finish.inputTokens ?? 0
            summary.outputTokens += finish.outputTokens ?? 0
            summary.servedModel = finish.servedModel ?? summary.servedModel
            if finish.reason == .refusal {
                summary.ending = .refused
                return summary
            }
            // A turn cut by the output limit may hold half a tool call: none of them is run.
            if finish.reason == .length {
                summary.ending = .truncated
                return summary
            }
            guard !calls.isEmpty else { return summary }
            messages.append(
                ModelMessage(role: .assistant, text: text, toolCalls: calls, providerState: finish.providerState))

            var gaveUp = false
            for call in calls {
                summary.toolCalls += 1
                let outcome: ToolOutcome
                if summary.toolCalls > budget.maxToolCalls {
                    outcome = .failure(L("Limite de chamadas de ferramenta desta resposta atingido."))
                } else if let tool = offered.first(where: { $0.name == call.name }) {
                    let problems =
                        call.arguments.map { SchemaValidator.errors(in: $0, against: tool.schema) }
                        ?? ["os argumentos não são JSON válido"]
                    if problems.isEmpty, let arguments = call.arguments {
                        outcome = await host.run(tool: tool, arguments: arguments)
                    } else {
                        // Invalid output changes nothing. It goes back once so the model can fix it.
                        repairs += 1
                        gaveUp = gaveUp || repairs > budget.maxRepairs
                        outcome = .failure(
                            L("Argumentos inválidos: {1}. Nada foi alterado.", problems.joined(separator: "; ")))
                    }
                } else {
                    repairs += 1
                    gaveUp = gaveUp || repairs > budget.maxRepairs
                    outcome = .failure(L("Ferramenta desconhecida: {1}.", call.name))
                }
                emit(.tool(name: call.name, outcome: outcome))
                messages.append(
                    ModelMessage(role: .tool, text: outcome.text, toolCallID: call.id, isError: outcome.isError))
            }
            if gaveUp {
                summary.ending = .invalidOutput
                return summary
            }
            if summary.toolCalls >= budget.maxToolCalls {
                summary.ending = .budgetExhausted
                return summary
            }
        }
    }
}
