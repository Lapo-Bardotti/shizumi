import Foundation
import ShizumiCore
import ShizumiLocalization

#if canImport(FoundationModels)
    import FoundationModels

    /// Apple's on-device model, when the Mac and the system offer it. It answers in text only:
    /// tools here need a schema known when the app is built, so it reads and proposes nothing.
    /// The system model is used without tool calling.
    public struct SystemModelProvider: ModelProvider {
        public let descriptor = ProviderDescriptor(
            id: "system", kind: .foundationModels, model: "Apple", isCloud: false,
            capabilities: ProviderCapabilities(tools: false, structuredOutput: false))

        public init() {}

        public func availability() async -> ProviderAvailability {
            switch SystemLanguageModel.default.availability {
            case .available: .available
            case .unavailable(.deviceNotEligible): .unavailable(L("Este Mac não oferece o modelo da Apple."))
            case .unavailable(.appleIntelligenceNotEnabled): .unavailable(L("Apple Intelligence está desligada."))
            case .unavailable(.modelNotReady): .unavailable(L("O modelo da Apple ainda está sendo baixado."))
            case .unavailable: .unavailable(L("O modelo da Apple não está disponível."))
            }
        }

        public func stream(_ request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
            // The session is rebuilt per request from the conversation, the same way the other providers are fed.
            let earlier = request.messages.dropLast().map { message -> String in
                let who = message.role == .user ? "Pessoa" : "Assistente"
                return "\(who): \(message.text)"
            }
            let prompt = request.messages.last?.text ?? ""
            let instructions = ([request.system] + (earlier.isEmpty ? [] : ["Conversa até aqui:"] + earlier))
                .joined(separator: "\n")
            return AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        let session = LanguageModelSession(instructions: instructions)
                        var sent = ""
                        // Each snapshot holds the whole answer so far; only the new part is passed on.
                        for try await snapshot in session.streamResponse(to: prompt) {
                            try Task.checkCancellation()
                            let full = snapshot.content
                            if full.hasPrefix(sent), full.count > sent.count {
                                continuation.yield(.text(String(full.dropFirst(sent.count))))
                                sent = full
                            }
                        }
                        continuation.yield(.finished(ModelFinish(reason: .stop)))
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }
#endif
