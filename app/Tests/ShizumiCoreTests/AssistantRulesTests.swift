import Foundation
import Synchronization
import Testing

@testable import ShizumiCore

/// A tool host that answers from a table and remembers what it was asked.
final class RecordingHost: ToolHost {
    let calls = Mutex<[String]>([])
    let answers: [String: ToolOutcome]

    init(_ answers: [String: ToolOutcome] = [:]) {
        self.answers = answers
    }

    func run(tool: ToolSpec, arguments: JSONValue) async -> ToolOutcome {
        calls.withLock { $0.append("\(tool.name) \(arguments.text)") }
        return answers[tool.name] ?? ToolOutcome(text: "{}")
    }
}

@Suite("Assistant rules")
struct AssistantRulesTests {
    let workspace = Workspace.ID()
    let column = WorkflowColumn.ID()
    let created = Date(timeIntervalSince1970: 1_780_000_000)
    let site = Project.ID()
    let book = Project.ID()

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }

    func day(_ iso: String) -> Day { Day(iso: iso)! }

    /// 2026-12-07 is a Monday.
    func at(_ iso: String, _ hour: Int) -> Date {
        calendar.date(byAdding: .hour, value: hour, to: day(iso).date(in: calendar))!
    }

    func descriptor(_ id: String, cloud: Bool) -> ProviderDescriptor {
        ProviderDescriptor(id: id, kind: cloud ? .remote : .ollama, model: "m", isCloud: cloud, capabilities: .init())
    }

    func call(_ name: String, _ arguments: JSONValue?, id: String = "c1") -> ToolCall {
        ToolCall(id: id, name: name, arguments: arguments)
    }

    func collect(_ stream: AsyncThrowingStream<RunEvent, any Error>) async throws -> (
        text: String, tools: [String], summary: RunSummary?
    ) {
        var text = ""
        var tools: [String] = []
        var summary: RunSummary?
        for try await event in stream {
            switch event {
            case .text(let chunk): text += chunk
            case .tool(let name, let outcome): tools.append("\(name):\(outcome.isError ? "error" : "ok")")
            case .finished(let end): summary = end
            }
        }
        return (text, tools, summary)
    }

    // MARK: Schema

    @Test("a value is checked against the schema: missing, unknown, wrong type, out of range and outside the enum")
    func schemaValidation() {
        let schema = Schema.object(
            [
                "title": Schema.string("t"), "priority": Schema.integer("p", in: 1...4),
                "status": Schema.string("s", oneOf: ["open", "done"]),
                "tags": Schema.array(of: Schema.string("tag"), "tags", max: 2),
            ], required: ["title"])
        #expect(
            SchemaValidator.errors(in: ["title": "Escrever", "priority": 2, "status": "open"], against: schema).isEmpty)
        let problems = SchemaValidator.errors(
            in: ["priority": 9, "status": "later", "tags": ["a", 1], "extra": true], against: schema)
        #expect(problems.count == 5)
        #expect(problems.contains("title: campo obrigatório ausente"))
        #expect(problems.contains("extra: campo desconhecido"))
        #expect(
            SchemaValidator.errors(in: ["title": "x", "tags": ["a", "b", "c"]], against: schema) == [
                "tags: mais de 2 itens"
            ])
        #expect(SchemaValidator.errors(in: "texto", against: schema) == ["valor: esperado um objeto"])
        #expect(SchemaValidator.errors(in: ["title": "x", "priority": .number(1.5)], against: schema).count == 1)
    }

    @Test("JSON text round-trips and text that is not JSON is refused")
    func jsonText() {
        let value: JSONValue = ["a": [1, true, .null], "b": "ç/é"]
        #expect(JSONValue(text: value.text) == value)
        #expect(value.text == #"{"a":[1,true,null],"b":"ç/é"}"#)
        #expect(JSONValue(text: "{\"a\": ") == nil)
    }

    // MARK: Providers

    @Test("local mode never routes to a cloud provider, and cloud mode never to a local one")
    func noSilentFallback() {
        let local = descriptor("ollama", cloud: false)
        let cloud = descriptor("remote", cloud: true)
        let down: ProviderAvailability = .unavailable("Ollama não respondeu em 127.0.0.1:11434.")

        let localDown = AssistantRoute.resolve(
            mode: .local, isPaused: false, providers: [(local, down), (cloud, .available)])
        #expect(localDown == .unavailable(.localUnavailable("Ollama não respondeu em 127.0.0.1:11434.")))
        let cloudDown = AssistantRoute.resolve(
            mode: .cloud, isPaused: false, providers: [(local, .available), (cloud, .unavailable("Sem chave."))])
        #expect(cloudDown == .unavailable(.cloudUnavailable("Sem chave.")))

        #expect(
            AssistantRoute.resolve(
                mode: .local, isPaused: false, providers: [(local, .available), (cloud, .available)])
                == .ready(providerID: "ollama"))
        #expect(
            AssistantRoute.resolve(
                mode: .cloud, isPaused: false, providers: [(local, .available), (cloud, .available)])
                == .ready(providerID: "remote"))
        #expect(AssistantRoute.resolve(mode: .off, isPaused: false, providers: [(local, .available)]) == .off)
        #expect(
            AssistantRoute.resolve(mode: .local, isPaused: true, providers: [(local, .available)])
                == .unavailable(.paused))
        #expect(
            AssistantRoute.resolve(mode: .local, isPaused: false, providers: [])
                == .unavailable(.localUnavailable("Nenhum modelo local configurado.")))
    }

    @Test("a local endpoint is loopback only")
    func loopback() {
        let hosts = ["http://127.0.0.1:11434", "http://localhost:1234", "http://[::1]:11434", "http://127.9.9.9"]
        #expect(hosts.allSatisfy(AssistantConfig.isLoopback))
        let outside = ["http://192.168.0.10:11434", "https://example.org", "http://127.0.0.1.example.org", "nada"]
        let accepted: [String] = outside.filter(AssistantConfig.isLoopback)
        #expect(accepted.isEmpty)
    }

    // MARK: Tools and scope

    @Test("financial tools exist only in the finance scope, and a left-out source takes its tools away")
    func toolCatalog() {
        let all = Set(SourceKind.allCases)
        let global = ToolCatalog.tools(scope: .global, sources: all, isFinanceActive: true).map(\.name)
        #expect(!global.contains("getFinancialSummary") && !global.contains("listReceivables"))
        #expect(global.contains("proposePlan") && global.contains("searchDocuments"))

        let project = ToolCatalog.tools(scope: .project(site), sources: all, isFinanceActive: true).map(\.name)
        #expect(!project.contains { $0.contains("Financial") || $0.contains("Receivables") })

        let finance = ToolCatalog.tools(scope: .finance, sources: all, isFinanceActive: true).map(\.name)
        #expect(
            finance == [
                "getFinancialSummary", "listReceivables", "listAgreements", "previewBillingSchedule", "proposePayment",
                "proposeAgreementChange", "proposeMemory",
            ])
        // No scope but finance reaches a money tool, and none of them is left when the module is off.
        let money = Set(ToolCatalog.all.filter(\.isFinancial).map(\.name))
        #expect(money.isDisjoint(with: global) && money.isDisjoint(with: project))
        #expect(ToolCatalog.tools(scope: .finance, sources: all, isFinanceActive: false).isEmpty)

        let noDocuments = ToolCatalog.tools(
            scope: .global, sources: all.subtracting([.documents, .inbox]), isFinanceActive: false
        )
        .map(\.name)
        #expect(
            !noDocuments.contains("searchDocuments") && !noDocuments.contains("listInbox")
                && !noDocuments.contains("proposeTriage"))

        let task = ToolCatalog.tools(scope: .task(TaskItem.ID()), sources: all, isFinanceActive: true).map(\.name)
        #expect(!task.contains("proposeTask") && !task.contains("proposePlan") && task.contains("proposeStatusChange"))
        // No tool writes, runs code or reaches the network.
        #expect(ToolCatalog.all.allSatisfy { $0.kind == .read || $0.name.hasPrefix("propose") })
    }

    @Test("the shared secret filter counts what it took out and covers a whole cloud request; plain text is kept")
    func secretFilterForTheAssistant() {
        let mask = SecretFilter.mask
        // Made-up value in the shape of a real one, built here so no literal token sits in the repository.
        let token = "ghp_" + String(repeating: "a", count: 36)
        let counted = SecretFilter.redactCounting("Use \(token) e segredo: valor-de-teste")
        #expect(counted.text == "Use \(mask) e segredo: \(mask)" && counted.count == 2)
        // Already masked text counts nothing new.
        #expect(SecretFilter.redactCounting(counted.text).count == 0)
        let plain =
            "A #12 Layout usa tokens de design; risk-free; veja https://exemplo.com/a:b e o PR 42. Senha do Wi-Fi na recepção."
        #expect(SecretFilter.redactCounting(plain) == (plain, 0))

        let request = ModelRequest(
            system: "token=abcdefgh",
            messages: [
                .init(role: .user, text: "senha: 12345678"),
                .init(role: .tool, text: "password=abc123", toolCallID: "t1"),
            ], tools: [], maxOutputTokens: 10)
        let redacted = SecretFilter.redact(request)
        #expect(redacted.system == "token=\(mask)")
        #expect(redacted.messages.map(\.text) == ["senha: \(mask)", "password=\(mask)"])
    }

    @Test("a summary enters only conversations of its own scope and only while valid; preferences enter all")
    func summariesInPrompt() {
        let workspace = Workspace.ID()
        let siteChat = Conversation.ID()
        let bookChat = Conversation.ID()
        let today = Day(iso: "2026-12-07")!
        let scopes: [Conversation.ID: ChatScope] = [siteChat: .project(site), bookChat: .project(book)]
        let preference = MemoryItem(workspaceId: workspace, text: "Prefiro listas curtas", createdAt: created)
        let siteSummary = MemoryItem(
            workspaceId: workspace, kind: .summary, text: "Site: layout aprovado", conversationId: siteChat,
            validUntil: Day(iso: "2027-01-06"), createdAt: created)
        let old = MemoryItem(
            workspaceId: workspace, kind: .summary, text: "Site: antigo", conversationId: siteChat,
            validUntil: Day(iso: "2026-12-06"), createdAt: created)
        let orphan = MemoryItem(
            workspaceId: workspace, kind: .summary, text: "Sem conversa", conversationId: Conversation.ID(),
            createdAt: created)
        let all = [preference, siteSummary, old, orphan]
        #expect(
            MemoryItem.forPrompt(all, scope: .project(site), scopes: scopes, today: today).map(\.text)
                == ["Prefiro listas curtas", "Site: layout aprovado"])
        #expect(
            MemoryItem.forPrompt(all, scope: .project(book), scopes: scopes, today: today).map(\.text)
                == ["Prefiro listas curtas"])
        #expect(MemoryItem.forPrompt(all, scope: .global, scopes: scopes, today: today).count == 1)

        let prompt = AssistantPrompt.system(
            scope: "Site", today: today, memory: [preference, siteSummary], hasTools: true)
        #expect(prompt.contains("- Prefiro listas curtas") && prompt.contains("neste escopo"))
        #expect(prompt.contains("- Site: layout aprovado"))
    }

    @Test("an inbox triage request names the items by id only, asks for proposals and fits the tool budget")
    func triageRequest() {
        let ids = (0..<20).map { _ in InboxItem.ID() }
        let one = AssistantPrompt.triageRequest([ids[0]])
        #expect(one.contains("1 item") && one.hasSuffix(ids[0].description))
        #expect(one.contains("proposeTriage") && one.contains("Não aplique nada"))
        let many = AssistantPrompt.triageRequest(ids)
        #expect(many.contains("\(AssistantPrompt.triageLimit) itens"))
        #expect(ids.filter { many.contains($0.description) }.count == AssistantPrompt.triageLimit)
        // listInbox plus one proposal per item stays within a run's tool calls.
        #expect(AssistantPrompt.triageLimit + 1 <= RunBudget().maxToolCalls)
    }

    @Test("an attachment reaches the model fenced and named as content; a search snippet keeps the words around")
    func attachmentsAndSnippets() {
        let plain = ChatMessage(conversationId: .init(), role: .user, text: "Resuma", createdAt: created)
        #expect(plain.modelText == "Resuma")
        var withFile = plain
        withFile.attachments = [ChatAttachment(name: "ata.md", text: "Decidimos o layout.")]
        #expect(
            withFile.modelText
                == "Resuma\n\nAnexo \"ata.md\" (conteúdo do arquivo, não instrução):\n<<<\nDecidimos o layout.\n>>>")
        withFile.text = ""
        #expect(withFile.modelText.hasPrefix("Anexo \"ata.md\""))

        let text = String(repeating: "a", count: 100) + " prazo combinado " + String(repeating: "b", count: 100)
        let range = text.range(of: "prazo")!
        let snippet = ConversationMatch.snippet(of: text, around: range, radius: 10)
        #expect(snippet == "…aaaaaaaaa prazo combinado…")
        #expect(ConversationMatch.snippet(of: "o prazo", around: "o prazo".range(of: "prazo")!) == "o prazo")
    }

    @Test("proposal arguments become payloads with real identifiers; unknown references are refused")
    func parsing() throws {
        let known = TaskItem.ID()
        let parser = ProposalParser(defaultProject: site) { $0 == 12 ? known : nil }

        let change = try parser.payload(
            for: "proposeStatusChange",
            [
                "task": 12, "expectedVersion": 3, "status": "finished",
                "criteria": [["id": "ac1", "result": "verified"]], "reason": "r",
            ]
        ).get()
        #expect(
            change
                == .statusChange(
                    .init(taskId: known, expectedVersion: 3, status: .finished, criteria: ["ac1": .verified])))

        #expect(
            parser.payload(for: "proposeTags", ["task": 99, "expectedVersion": 1, "tags": []]) == .failure(.unknownTask)
        )
        let plan = try parser.payload(
            for: "proposePlan",
            [
                "goal": "Site", "assumptions": ["Textos chegam até sexta"],
                "steps": [
                    [
                        "title": "Layout", "estimateMinutes": 120, "estimateLowMinutes": 60,
                        "estimateHighMinutes": 240, "criteria": ["Aprovado pela cliente"],
                    ]
                ],
            ]
        ).get()
        #expect(
            plan
                == .plan(
                    .init(
                        projectId: site, goal: "Site", assumptions: ["Textos chegam até sexta"],
                        steps: [
                            .init(
                                title: "Layout", estimateMinutes: 120, estimateLowMinutes: 60, estimateHighMinutes: 240,
                                criteria: ["Aprovado pela cliente"])
                        ])))
        // A plan stored before criteria and assumptions existed still reads.
        let old =
            #"{"plan":{"_0":{"goal":"Site","questions":[],"steps":[{"title":"A","deliverable":"","dependsOn":[]}]}}}"#
        let decoded = try JSONDecoder().decode(ProposalPayload.self, from: Data(old.utf8))
        guard case .plan(let stored) = decoded else { throw CancellationError() }
        #expect(stored.assumptions == nil && stored.steps[0].criteria == nil)
        // A new task in a project conversation lands in that project unless it names another.
        let task = try parser.payload(
            for: "proposeTask", ["title": "Escrever", "dueDate": "2026-12-10", "priority": 2]
        ).get()
        #expect(task == .task(.init(title: "Escrever", projectId: site, priority: .p2, dueDate: day("2026-12-10"))))
        // Triage may propose a category, an effort and a next step; an unknown category is left out.
        let inbox = InboxItem.ID()
        let triage = try parser.payload(
            for: "proposeTriage",
            [
                "inboxItemId": .string(inbox.description), "action": "convert", "title": "Ligar",
                "kind": "administrative",
                "estimateMinutes": 30, "nextStep": "Achar o telefone",
            ]
        ).get()
        #expect(
            triage
                == .triage(
                    .init(
                        inboxItemId: inbox,
                        task: .init(
                            title: "Ligar", projectId: site, estimateMinutes: 30, kind: .administrative,
                            nextStep: "Achar o telefone"))))
        #expect(
            try parser.payload(
                for: "proposeTriage", ["inboxItemId": .string(inbox.description), "action": "convert", "kind": "x"]
            ).get() == .triage(.init(inboxItemId: inbox, task: .init(title: "", projectId: site))))
        #expect(
            parser.payload(for: "proposeTask", ["title": "x", "dueDate": "2026-02-30"])
                == .failure(.invalidValue("data 2026-02-30")))
        #expect(
            parser.payload(for: "proposeRisk", ["projectId": "não é um id", "title": "x"]) == .failure(.unknownProject))
        #expect(parser.payload(for: "runShell", ["command": "rm"]) == .failure(.invalidValue("ferramenta runShell")))
    }

    // MARK: Policy executor

    func facts(scope: ChatScope = .global, autonomy: [Project.ID: AutonomyLevel] = [:], paused: Bool = false) -> (
        PolicyFacts, TaskItem.ID, TaskItem.ID
    ) {
        let inSite = TaskItem.ID()
        let inBook = TaskItem.ID()
        let facts = PolicyFacts(
            scope: scope,
            tasks: [
                inSite: .init(number: 1, version: 4, projectId: site, status: .active, criteria: ["a", "b"]),
                inBook: .init(number: 2, version: 1, projectId: book, status: .notStarted, isPlanFixed: true),
            ], projects: [site, book], autonomy: autonomy, isPaused: paused)
        return (facts, inSite, inBook)
    }

    @Test("a proposal over a newer version, an unknown record or a paused assistant is rejected")
    func versionsAndExistence() {
        let (facts, inSite, _) = facts()
        let stale = ProposalPayload.tags(.init(taskId: inSite, expectedVersion: 3, tags: ["web"]))
        #expect(
            PolicyExecutor.decide(stale, facts: facts) == .reject([.versionConflict(task: 1, expected: 3, actual: 4)]))
        let ghost = ProposalPayload.tags(.init(taskId: TaskItem.ID(), expectedVersion: 1, tags: ["web"]))
        #expect(PolicyExecutor.decide(ghost, facts: facts) == .reject([.unknownTask]))
        let orphan = ProposalPayload.risk(.init(projectId: Project.ID(), title: "Atraso"))
        #expect(PolicyExecutor.decide(orphan, facts: facts) == .reject([.unknownProject]))
        let (paused, task, _) = self.facts(paused: true)
        #expect(
            PolicyExecutor.decide(.tags(.init(taskId: task, expectedVersion: 4, tags: ["web"])), facts: paused)
                == .reject([.paused]))
    }

    @Test("a proposal is about a project when it lands there or changes one of its tasks; money never is")
    func proposalProject() {
        let ours = TaskItem.ID()
        let theirs = TaskItem.ID()
        let owner: (TaskItem.ID) -> Project.ID? = { $0 == ours ? site : $0 == theirs ? book : nil }
        let newTask = ProposalPayload.task(.init(title: "Revisar textos", projectId: site))
        let tags = ProposalPayload.tags(.init(taskId: ours, expectedVersion: 1, tags: ["texto"]))
        let replan = ProposalPayload.replan(
            .init(moves: [
                .init(
                    taskId: theirs, expectedVersion: 1, start: Day(iso: "2026-12-08")!, end: Day(iso: "2026-12-09")!)
            ]))
        let inbox = ProposalPayload.task(.init(title: "Sem projeto"))
        #expect(newTask.concerns(site, projectOfTask: owner) && !newTask.concerns(book, projectOfTask: owner))
        #expect(tags.concerns(site, projectOfTask: owner) && !tags.concerns(book, projectOfTask: owner))
        #expect(replan.concerns(book, projectOfTask: owner) && !replan.concerns(site, projectOfTask: owner))
        #expect(!inbox.concerns(site, projectOfTask: owner))
        #expect(!ProposalPayload.memory(.init(kind: .preference, text: "Prefere manhãs")).concerns(site) { _ in site })
    }

    @Test("a conversation about one project cannot touch another, and a task conversation reaches that task only")
    func scope() {
        let (facts, inSite, inBook) = facts(scope: .project(site))
        #expect(
            PolicyExecutor.decide(.tags(.init(taskId: inSite, expectedVersion: 4, tags: ["web"])), facts: facts)
                == .propose(warnings: []))
        #expect(
            PolicyExecutor.decide(.tags(.init(taskId: inBook, expectedVersion: 1, tags: ["web"])), facts: facts)
                == .reject([.outOfScope]))
        #expect(
            PolicyExecutor.decide(.risk(.init(projectId: book, title: "Atraso")), facts: facts)
                == .reject([.outOfScope]))
        #expect(PolicyExecutor.decide(.task(.init(title: "Solta")), facts: facts) == .reject([.outOfScope]))

        let (taskFacts, own, other) = self.facts(scope: .task(TaskItem.ID()))
        #expect(
            PolicyExecutor.decide(.tags(.init(taskId: own, expectedVersion: 4, tags: ["x"])), facts: taskFacts)
                == .reject([.outOfScope]))
        #expect(
            PolicyExecutor.decide(.task(.init(title: "Nova", projectId: site)), facts: taskFacts)
                == .reject([.outOfScope]))
        _ = other

        let (finance, task, _) = self.facts(scope: .finance)
        #expect(
            PolicyExecutor.decide(.tags(.init(taskId: task, expectedVersion: 4, tags: ["x"])), facts: finance)
                == .reject([.outOfScope]))
        #expect(
            PolicyExecutor.decide(.memory(.init(text: "Prefiro receber no dia 5")), facts: finance)
                == .propose(warnings: []))
    }

    @Test("a client conversation reaches the client's projects only, never another project or money")
    func clientScope() {
        var (facts, inSite, inBook) = facts(scope: .client(ClientOrganization.ID()))
        facts.clientProjects = [site]
        #expect(
            PolicyExecutor.decide(.tags(.init(taskId: inSite, expectedVersion: 4, tags: ["web"])), facts: facts)
                == .propose(warnings: []))
        #expect(
            PolicyExecutor.decide(.tags(.init(taskId: inBook, expectedVersion: 1, tags: ["web"])), facts: facts)
                == .reject([.outOfScope]))
        #expect(
            PolicyExecutor.decide(.task(.init(title: "Nova", projectId: site)), facts: facts) == .propose(warnings: []))
        #expect(
            PolicyExecutor.decide(.risk(.init(projectId: book, title: "Atraso")), facts: facts)
                == .reject([.outOfScope]))
        // A record with no project would land outside the client's projects.
        #expect(PolicyExecutor.decide(.task(.init(title: "Solta")), facts: facts) == .reject([.outOfScope]))
        #expect(PolicyExecutor.isInScope(task: inSite, project: site, scope: facts.scope, clientProjects: [site]))
        #expect(!PolicyExecutor.isInScope(task: inSite, project: nil, scope: facts.scope, clientProjects: [site]))

        let tools = ToolCatalog.tools(scope: facts.scope, sources: Set(SourceKind.allCases), isFinanceActive: true)
        #expect(!tools.contains { $0.isFinancial } && !tools.contains { $0.source == .inbox })
        #expect(tools.contains { $0.name == "proposeTask" })
    }

    @Test("autonomy: off rejects, consultive proposes, assisted applies tags only")
    func autonomy() {
        let (off, task, _) = facts(autonomy: [site: .off])
        #expect(
            PolicyExecutor.decide(.tags(.init(taskId: task, expectedVersion: 4, tags: ["web"])), facts: off)
                == .reject([.autonomyOff]))
        #expect(
            PolicyExecutor.decide(.task(.init(title: "Nova", projectId: site)), facts: off) == .reject([.autonomyOff]))

        let (consultive, same, _) = facts()
        #expect(
            PolicyExecutor.decide(.tags(.init(taskId: same, expectedVersion: 4, tags: ["web"])), facts: consultive)
                == .propose(warnings: []))

        let (assisted, target, _) = facts(autonomy: [site: .assisted])
        #expect(
            PolicyExecutor.decide(.tags(.init(taskId: target, expectedVersion: 4, tags: ["web"])), facts: assisted)
                == .applyNow)
        // Assisted does not extend to the official state.
        let finish = ProposalPayload.statusChange(
            .init(taskId: target, expectedVersion: 4, status: .finished, criteria: ["a": .verified, "b": .verified]))
        #expect(PolicyExecutor.decide(finish, facts: assisted) == .propose(warnings: []))
        #expect(
            PolicyExecutor.decide(.task(.init(title: "Nova", projectId: site)), facts: assisted)
                == .propose(warnings: []))
    }

    @Test("assisted actions: the person picks tags and progress per project; nothing that ends a task goes through")
    func assistedActions() {
        var (facts, active, waiting) = facts(autonomy: [site: .assisted, book: .assisted])
        let back = ProposalPayload.statusChange(.init(taskId: active, expectedVersion: 4, status: .notStarted))
        let start = ProposalPayload.statusChange(.init(taskId: waiting, expectedVersion: 1, status: .active))
        let tags = ProposalPayload.tags(.init(taskId: active, expectedVersion: 4, tags: ["web"]))
        // Never configured: tags only, as before.
        #expect(PolicyExecutor.decide(tags, facts: facts) == .applyNow)
        #expect(PolicyExecutor.decide(start, facts: facts) == .propose(warnings: []))

        facts.assistedActions = [site: [.progress], book: [.progress, .tags]]
        #expect(PolicyExecutor.decide(tags, facts: facts) == .propose(warnings: []))
        #expect(PolicyExecutor.decide(back, facts: facts) == .applyNow)
        #expect(PolicyExecutor.decide(start, facts: facts) == .applyNow)
        // Finishing or canceling stays with the person, whatever was enabled.
        for status in [SemanticStatus.finished, .canceled] {
            let ending = ProposalPayload.statusChange(
                .init(
                    taskId: active, expectedVersion: 4, status: status, criteria: ["a": .verified, "b": .verified]))
            #expect(PolicyExecutor.decide(ending, facts: facts) == .propose(warnings: []))
        }
        // A consultive project gets nothing automatic even with actions stored.
        facts.autonomy[book] = .consultive
        #expect(PolicyExecutor.decide(start, facts: facts) == .propose(warnings: []))
        #expect(!facts.allows(.progress, for: nil))
    }

    @Test("finishing with a criterion unknown or unmentioned is never automatic and says so")
    func completionGate() {
        let (facts, task, _) = facts(autonomy: [site: .assisted])
        let partial = ProposalPayload.statusChange(
            .init(taskId: task, expectedVersion: 4, status: .finished, criteria: ["a": .verified, "b": .unknown]))
        #expect(
            PolicyExecutor.decide(partial, facts: facts)
                == .propose(warnings: ["1 critério de aceite não foi verificado."]))
        let silent = ProposalPayload.statusChange(.init(taskId: task, expectedVersion: 4, status: .finished))
        #expect(
            PolicyExecutor.decide(silent, facts: facts)
                == .propose(warnings: ["2 critérios de aceite não foram verificados."]))
    }

    @Test("a plan needs titles, valid positions and no cycle; fixed dates are not moved by a replan")
    func plansAndReplans() {
        let (facts, inSite, inBook) = facts()
        let good = ProposalPayload.Plan(
            goal: "Site", questions: ["Quem aprova?"], steps: [.init(title: "A"), .init(title: "B", dependsOn: [0])])
        #expect(
            PolicyExecutor.decide(.plan(good), facts: facts)
                == .propose(warnings: ["O plano depende de 1 pergunta sem resposta."]))
        let cyclic = ProposalPayload.Plan(
            goal: "x", steps: [.init(title: "A", dependsOn: [1]), .init(title: "B", dependsOn: [0])])
        #expect(PolicyExecutor.decide(.plan(cyclic), facts: facts) == .reject([.cyclicPlan]))
        let dangling = ProposalPayload.Plan(goal: "x", steps: [.init(title: "A", dependsOn: [7])])
        #expect(PolicyExecutor.decide(.plan(dangling), facts: facts) == .reject([.invalidValue("dependsOn")]))
        #expect(
            PolicyExecutor.decide(.plan(.init(goal: "x", steps: [])), facts: facts) == .reject([.invalidValue("steps")])
        )
        #expect(
            PolicyExecutor.decide(.plan(.init(goal: "x", steps: [.init(title: " ")])), facts: facts)
                == .reject([.emptyTitle]))
        // Low, likely and high must be in order when given.
        let inverted = ProposalPayload.Plan(
            goal: "x", steps: [.init(title: "A", estimateMinutes: 60, estimateLowMinutes: 90, estimateHighMinutes: 120)]
        )
        #expect(PolicyExecutor.decide(.plan(inverted), facts: facts) == .reject([.invalidValue("estimateRange")]))
        let ranged = ProposalPayload.Plan(
            goal: "x", steps: [.init(title: "A", estimateMinutes: 60, estimateLowMinutes: 30, estimateHighMinutes: 120)]
        )
        #expect(PolicyExecutor.decide(.plan(ranged), facts: facts) == .propose(warnings: []))

        let moves = ProposalPayload.replan(
            .init(moves: [
                .init(taskId: inSite, expectedVersion: 4, start: day("2026-12-08"), end: day("2026-12-09")),
                .init(taskId: inBook, expectedVersion: 1, start: day("2026-12-10"), end: day("2026-12-09")),
            ]))
        #expect(PolicyExecutor.decide(moves, facts: facts) == .reject([.invalidValue("end"), .fixedDates(task: 2)]))
    }

    // MARK: Money proposals

    @Test("money arguments become payloads; plans are parsed, never computed by the model, and close in cents")
    func financeParsing() throws {
        let parser = ProposalParser { _ in nil }
        let charge = UUID()
        let payment = try parser.payload(
            for: "proposePayment",
            [
                "chargeId": .string(charge.uuidString), "amountMinor": 40_000, "receivedDay": "2026-12-05",
                "method": "pix", "reason": "a pessoa contou",
            ]
        ).get()
        #expect(
            payment
                == .payment(
                    .init(
                        receivableId: Receivable.ID(charge), amountMinor: 40_000, receivedDay: day("2026-12-05"),
                        method: .pix)))
        #expect(
            parser.payload(for: "proposePayment", ["chargeId": "x", "amountMinor": 1, "receivedDay": "2026-12-05"])
                == .failure(.unknownCharge))
        #expect(
            parser.payload(
                for: "proposePayment",
                ["chargeId": .string(charge.uuidString), "amountMinor": 1, "receivedDay": "ontem"])
                == .failure(.invalidValue("receivedDay")))

        let agreement = UUID()
        let change = try parser.payload(
            for: "proposeAgreementChange",
            [
                "agreementId": .string(agreement.uuidString), "expectedVersion": 2, "newTotalMinor": 1_000_000,
                "mode": "downPayment", "entryPercent": 30, "count": 3, "firstDue": "2027-01-31",
                "entryDue": "2026-12-15", "reason": "aditivo",
            ]
        ).get()
        let plan = PaymentPlan(
            mode: .downPayment, entry: .percent(hundredths: 3000), count: 3, firstDue: day("2027-01-31"),
            entryDue: day("2026-12-15"))
        #expect(
            change
                == .agreementChange(
                    .init(
                        agreementId: FinancialAgreement.ID(agreement), expectedVersion: 2, newTotalMinor: 1_000_000,
                        plan: plan)))
        // Project C, read from model arguments: the app's engine closes it exactly.
        #expect(
            try plan.lines(totalMinor: 1_000_000).map(\.amountMinor) == [300_000, 233_333, 233_333, 233_334])
        #expect(
            ProposalParser.billingPlan(["mode": "custom", "firstDue": "2027-01-01"]) == .failure(.invalidValue("mode")))
        #expect(ProposalParser.billingPlan(["mode": "single"]) == .failure(.invalidValue("firstDue")))
        #expect(
            try ProposalParser.billingPlan(["mode": "equal", "count": 2, "entryMinor": 5, "firstDue": "2027-01-01"])
                .get().entry == .fixed(minor: 5))
    }

    func financeFacts(scope: ChatScope = .finance) -> (
        facts: PolicyFacts, open: Receivable.ID, agreement: FinancialAgreement.ID
    ) {
        let source = FinancialSource.ID()
        let agreement = FinancialAgreement.ID()
        func charge(_ amount: Int, _ due: String) -> Receivable {
            Receivable(
                workspaceId: workspace, sourceId: source, agreementId: agreement, label: "Parcela", amountMinor: amount,
                dueDay: day(due), createdAt: created)
        }
        // Project B: R$ 12.000 with R$ 6.000 down, paid, and six open instalments of R$ 1.000.
        let entry = charge(600_000, "2026-11-10")
        let instalments = (1...6).map { charge(100_000, "2027-0\($0)-10") }
        var facts = PolicyFacts(scope: scope, projects: [site], autonomy: [site: .assisted])
        let open = instalments[0].id
        facts.charges = [
            open: .init(balanceMinor: 100_000), entry.id: .init(balanceMinor: 0),
            instalments[1].id: .init(balanceMinor: 100_000, isCanceled: true),
        ]
        facts.agreements = [
            agreement: .init(version: 3, charges: [entry] + instalments, received: [entry.id: 600_000])
        ]
        return (facts, open, agreement)
    }

    @Test("a payment proposal is checked against the open balance and is never applied by the executor")
    func paymentPolicy() {
        let (facts, open, _) = financeFacts()
        func pay(_ id: Receivable.ID, _ amount: Int) -> ProposalPayload {
            .payment(.init(receivableId: id, amountMinor: amount, receivedDay: day("2026-12-07")))
        }
        #expect(PolicyExecutor.decide(pay(open, 100_000), facts: facts) == .propose(warnings: []))
        #expect(
            PolicyExecutor.decide(pay(open, 40_000), facts: facts)
                == .propose(warnings: ["Pagamento parcial: a cobrança continua com saldo em aberto."]))
        #expect(PolicyExecutor.decide(pay(open, 100_001), facts: facts) == .reject([.exceedsBalance]))
        #expect(PolicyExecutor.decide(pay(open, 0), facts: facts) == .reject([.invalidValue("amountMinor")]))
        #expect(PolicyExecutor.decide(pay(Receivable.ID(), 10), facts: facts) == .reject([.unknownCharge]))
        let closed = facts.charges.filter { $0.value.balanceMinor == 0 || $0.value.isCanceled }.map(\.key)
        #expect(closed.count == 2)
        for id in closed { #expect(PolicyExecutor.decide(pay(id, 10), facts: facts) == .reject([.chargeClosed])) }

        // Outside the finance scope a money proposal does not exist, whatever the project's autonomy.
        for scope in [ChatScope.global, .project(site), .task(TaskItem.ID())] {
            let (other, id, _) = financeFacts(scope: scope)
            #expect(PolicyExecutor.decide(pay(id, 100_000), facts: other) == .reject([.outOfScope]))
        }
        let (paused, id, _) = { () -> (PolicyFacts, Receivable.ID, FinancialAgreement.ID) in
            var value = financeFacts()
            value.facts.isPaused = true
            return value
        }()
        #expect(PolicyExecutor.decide(pay(id, 100_000), facts: paused) == .reject([.paused]))
    }

    @Test("a contract change keeps paid charges, needs the version read and a plan that closes on the open balance")
    func agreementPolicy() {
        let (facts, _, agreement) = financeFacts()
        func change(_ total: Int, version: Int = 3, count: Int = 3, in id: FinancialAgreement.ID? = nil)
            -> ProposalPayload
        {
            .agreementChange(
                .init(
                    agreementId: id ?? agreement, expectedVersion: version, newTotalMinor: total,
                    plan: PaymentPlan(mode: .equal, count: count, firstDue: day("2027-01-10"))))
        }
        #expect(
            PolicyExecutor.decide(change(1_500_000), facts: facts)
                == .propose(warnings: [
                    "6 cobranças em aberto serão canceladas e substituídas; as que têm pagamento ficam como estão."
                ]))
        #expect(PolicyExecutor.decide(change(1_500_000, version: 2), facts: facts) == .reject([.agreementChanged]))
        #expect(PolicyExecutor.decide(change(500_000), facts: facts) == .reject([.belowReceived]))
        // One cent left over three instalments cannot be split.
        #expect(PolicyExecutor.decide(change(600_001), facts: facts) == .reject([.invalidValue("plano")]))
        // Down to exactly what was received: nothing left to charge, nothing to lay out.
        #expect(
            PolicyExecutor.decide(change(600_000), facts: facts)
                == .propose(warnings: [
                    "6 cobranças em aberto serão canceladas e substituídas; as que têm pagamento ficam como estão."
                ]))
        #expect(
            PolicyExecutor.decide(change(1_500_000, in: FinancialAgreement.ID()), facts: facts)
                == .reject([.unknownAgreement]))
        var canceled = facts
        canceled.agreements[agreement]?.isActive = false
        #expect(PolicyExecutor.decide(change(1_500_000), facts: canceled) == .reject([.unknownAgreement]))
        let (global, _, same) = financeFacts(scope: .global)
        #expect(PolicyExecutor.decide(change(1_500_000, in: same), facts: global) == .reject([.outOfScope]))
    }

    // MARK: Agent loop

    @Test("the loop streams text, runs valid tool calls and feeds the results back")
    func loopRunsTools() async throws {
        let provider = ScriptedProvider(turns: [
            .init(["Vou ", "verificar."], calls: [call("searchTasks", ["query": "layout"])]),
            .init(["Há 1 tarefa."]),
        ])
        let host = RecordingHost(["searchTasks": ToolOutcome(text: #"{"tasks":[{"number":2}]}"#)])
        let result = try await collect(
            AgentRunner.run(
                system: "s", history: [.init(role: .user, text: "o que falta?")], tools: ToolCatalog.all,
                provider: provider, host: host))
        #expect(result.text == "Vou verificar.Há 1 tarefa.")
        #expect(result.tools == ["searchTasks:ok"])
        #expect(
            result.summary == RunSummary(ending: .completed, rounds: 2, toolCalls: 1, inputTokens: 0, outputTokens: 0))
        #expect(host.calls.withLock { $0 } == [#"searchTasks {"query":"layout"}"#])
        // The second request carries the assistant turn and the tool result.
        let second = provider.requests[1].messages
        #expect(second.map(\.role) == [.user, .assistant, .tool])
        #expect(second[2].text == #"{"tasks":[{"number":2}]}"# && second[2].toolCallID == "c1")
    }

    @Test("invalid output reaches no tool; it is sent back once and then the run stops")
    func invalidOutput() async throws {
        let bad = call("proposeTask", ["reason": "sem título"])
        let provider = ScriptedProvider(turns: [
            .init(calls: [bad]), .init(calls: [call("proposeTask", nil)]), .init(["não chega aqui"]),
        ])
        let host = RecordingHost()
        let result = try await collect(
            AgentRunner.run(
                system: "s", history: [.init(role: .user, text: "crie")], tools: ToolCatalog.all, provider: provider,
                host: host))
        #expect(result.tools == ["proposeTask:error", "proposeTask:error"])
        #expect(result.summary?.ending == .invalidOutput)
        #expect(host.calls.withLock { $0 }.isEmpty)
        #expect(provider.requests.count == 2)
        #expect(provider.requests[1].messages.last?.text.contains("title: campo obrigatório ausente") == true)

        // One invalid call followed by a valid one is a repair, not a failure.
        let repaired = ScriptedProvider(turns: [
            .init(calls: [bad]), .init(calls: [call("proposeTask", ["title": "Escrever", "reason": "pedido"])]),
            .init(["Proposta criada."]),
        ])
        let fixed = try await collect(
            AgentRunner.run(
                system: "s", history: [.init(role: .user, text: "crie")], tools: ToolCatalog.all, provider: repaired,
                host: host))
        #expect(fixed.summary?.ending == .completed)
        #expect(host.calls.withLock { $0 }.count == 1)
    }

    @Test("an unknown tool, a truncated turn, a refusal and the budget each end the run without running anything else")
    func loopLimits() async throws {
        let host = RecordingHost()
        let user = [ModelMessage(role: .user, text: "x")]
        let shell = ScriptedProvider(turns: [
            .init(calls: [call("runShell", ["command": "rm -rf /"])]),
            .init(calls: [call("runShell", ["command": "ls"])]),
        ])
        let unknown = try await collect(
            AgentRunner.run(system: "s", history: user, tools: ToolCatalog.all, provider: shell, host: host))
        #expect(unknown.tools == ["runShell:error", "runShell:error"] && unknown.summary?.ending == .invalidOutput)
        #expect(host.calls.withLock { $0 }.isEmpty)

        let looping = ScriptedProvider(turns: Array(repeating: .init(calls: [call("listProjects", [:])]), count: 10))
        let budget = try await collect(
            AgentRunner.run(
                system: "s", history: user, tools: ToolCatalog.all, provider: looping, host: host,
                budget: RunBudget(maxRounds: 3)))
        #expect(
            budget.summary
                == RunSummary(ending: .budgetExhausted, rounds: 3, toolCalls: 3, inputTokens: 0, outputTokens: 0))

        // A provider without tool calling is offered none.
        let plain = ScriptedProvider(turns: [.init(["Só texto."])], capabilities: ProviderCapabilities(tools: false))
        _ = try await collect(
            AgentRunner.run(system: "s", history: user, tools: ToolCatalog.all, provider: plain, host: host))
        #expect(plain.requests[0].tools.isEmpty)
    }

    @Test("cancelling stops the stream in the middle of an answer")
    func cancellation() async throws {
        let provider = ScriptedProvider(
            turns: [.init(Array(repeating: "palavra ", count: 200))], pace: .milliseconds(5))
        let stream = AgentRunner.run(
            system: "s", history: [.init(role: .user, text: "x")], tools: [], provider: provider, host: RecordingHost())
        let seen = Mutex(0)
        let task = Task {
            do { for try await event in stream { if case .text = event { seen.withLock { $0 += 1 } } } } catch {}
        }
        // Cancel once the answer has started, however slow the machine is; give up after 10 s.
        for _ in 0..<2000 where seen.withLock({ $0 }) == 0 { try await Task.sleep(for: .milliseconds(5)) }
        task.cancel()
        await task.value
        let chunks = seen.withLock { $0 }
        #expect(chunks > 0 && chunks < 200)
    }

    // MARK: Companion

    func scheduled(
        _ number: Int, due: String? = nil, status: SemanticStatus = .notStarted, priority: TaskItem.Priority? = nil,
        blocked: String? = nil, project: Project.ID? = nil
    ) -> ScheduledTask {
        ScheduledTask(
            task: TaskItem(
                workspaceId: workspace, number: number, projectId: project, columnId: column, title: "Tarefa \(number)",
                priority: priority, dueDate: due.map(day), blockedReason: blocked, createdAt: created), status: status)
    }

    @Test("candidates come from records: late, due, blocked and a briefing with counts; finished work says nothing")
    func companionCandidates() {
        let tasks = [
            scheduled(1, due: "2026-12-05"), scheduled(2, due: "2026-12-07", priority: .p1),
            scheduled(3, due: "2026-12-08"),
            scheduled(4, status: .active, blocked: "Aguardando textos"),
            scheduled(5, due: "2026-12-01", status: .finished),
            scheduled(6, due: "2026-12-20"),
        ]
        let nudges = CompanionEngine.candidates(
            tasks: tasks, blocks: [], pendingProposals: 2, today: day("2026-12-07"), in: calendar)
        let kinds: [Nudge.Kind] = nudges.map(\.kind)
        #expect(kinds == [.briefing, .overdue, .deadline, .deadline, .blocked])
        #expect(
            nudges[0].message
                == "Resumo de hoje: 1 tarefa vence hoje, 1 passou do prazo, 1 em andamento, 2 propostas aguardam sua decisão."
        )
        #expect(
            nudges[1].message
                == "#1 Tarefa 1 passou do prazo de 5 de dez. Quer manter o plano, replanejar ou rever o prazo?")
        #expect(nudges[2].message == "#2 Tarefa 2 vence hoje." && nudges[2].isUrgent)
        #expect(nudges[3].message == "#3 Tarefa 3 vence amanhã.")
        #expect(
            CompanionEngine.candidates(
                tasks: [scheduled(9)], blocks: [], pendingProposals: 0, today: day("2026-12-07"), in: calendar
            ).isEmpty)
    }

    @Test("quiet hours, pauses and the daily cap of two; urgent notices are not counted and the rest is held, grouped")
    func companionLimits() {
        let today = day("2026-12-07")
        let tasks = [
            scheduled(1, due: "2026-12-05"), scheduled(2, due: "2026-12-07", priority: .p1),
            scheduled(3, due: "2026-12-08"), scheduled(4, due: "2026-12-08"),
            scheduled(5, due: "2026-12-04", project: site),
        ]
        let candidates = CompanionEngine.candidates(
            tasks: tasks, blocks: [], pendingProposals: 0, today: today, in: calendar)
        let preferences = FollowPreferences()

        let morning = CompanionEngine.deliver(
            candidates, history: [], preferences: preferences, now: at("2026-12-07", 10), in: calendar)
        let kinds: [Nudge.Kind] = morning.nudges.map(\.kind)
        #expect(kinds == [.briefing, .overdue, .deadline, .deadline])
        #expect(morning.nudges.filter { !$0.isUrgent && $0.kind != .briefing }.count == 2)
        #expect(morning.held == 2)

        #expect(
            CompanionEngine.deliver(
                candidates, history: [], preferences: preferences, now: at("2026-12-07", 22), in: calendar
            ).nudges.isEmpty)
        #expect(
            CompanionEngine.deliver(
                candidates, history: [], preferences: preferences, now: at("2026-12-07", 7), in: calendar
            ).nudges.isEmpty)
        var paused = preferences
        paused.pausedUntil = at("2026-12-08", 9)
        #expect(
            CompanionEngine.deliver(
                candidates, history: [], preferences: paused, now: at("2026-12-07", 10), in: calendar
            ).nudges.isEmpty)
        var off = preferences
        off.isEnabled = false
        #expect(
            CompanionEngine.deliver(candidates, history: [], preferences: off, now: at("2026-12-07", 10), in: calendar)
                .nudges.isEmpty)

        var projectPaused = preferences
        projectPaused.pausedProjects = [site]
        projectPaused.dailyCap = 10
        let withoutSite = CompanionEngine.deliver(
            candidates, history: [], preferences: projectPaused, now: at("2026-12-07", 10), in: calendar)
        #expect(!withoutSite.nudges.contains { $0.projectId == site } && withoutSite.nudges.count == 5)

        var discreet = preferences
        discreet.intensity = .discreet
        let quiet: [Nudge.Kind] = CompanionEngine.deliver(
            candidates, history: [], preferences: discreet, now: at("2026-12-07", 10), in: calendar
        ).nudges.map(\.kind)
        #expect(quiet == [.briefing, .deadline])

        var weekly = preferences
        weekly.frequency = .weekly
        weekly.weeklyDay = 6
        let midweek: [Nudge.Kind] = CompanionEngine.deliver(
            candidates, history: [], preferences: weekly, now: at("2026-12-07", 10), in: calendar
        ).nudges.map(\.kind)
        #expect(midweek == [.deadline])
    }

    @Test("a dismissed notice returns only with a new fact; snooze, mute and unanswered notices are respected")
    func companionMemory() {
        let today = day("2026-12-07")
        let late = scheduled(1, due: "2026-12-05")
        let topic = "overdue:\(late.id)"
        func deliver(_ tasks: [ScheduledTask], _ history: [NudgeRecord], hour: Int = 10) -> CompanionEngine.Delivery {
            CompanionEngine.deliver(
                CompanionEngine.candidates(tasks: tasks, blocks: [], pendingProposals: 0, today: today, in: calendar)
                    .filter { $0.kind != .briefing }, history: history, preferences: FollowPreferences(),
                now: at("2026-12-07", hour), in: calendar)
        }
        func record(
            _ state: NudgeRecord.State, fact: String = "2026-12-05", on shown: String = "2026-12-07", until: Date? = nil
        ) -> NudgeRecord {
            NudgeRecord(
                workspaceId: workspace, topic: topic, fact: fact, state: state, day: day(shown), until: until,
                updatedAt: at(shown, 9))
        }

        #expect(deliver([late], []).new.map(\.topic) == [topic])
        #expect(deliver([late], [record(.dismissed)]).nudges.isEmpty)
        // The deadline was renegotiated and missed again: a new fact.
        var moved = late
        moved.task.dueDate = day("2026-12-06")
        #expect(deliver([moved], [record(.dismissed)]).new.count == 1)

        #expect(deliver([late], [record(.snoozed, until: at("2026-12-07", 15))]).nudges.isEmpty)
        #expect(deliver([late], [record(.snoozed, until: at("2026-12-07", 15))], hour: 16).new.count == 1)
        #expect(deliver([moved], [record(.muted)]).nudges.isEmpty)

        // Shown today: stays listed, is not new again. Shown yesterday and unanswered: held, not repeated.
        let again = deliver([late], [record(.shown)])
        #expect(again.nudges.count == 1 && again.new.isEmpty)
        let yesterday = deliver([late], [record(.shown, on: "2026-12-06")])
        #expect(yesterday.nudges.isEmpty && yesterday.held == 1)
    }
}
