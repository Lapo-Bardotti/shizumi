import Foundation
import Testing

@testable import ShizumiCore

@Suite("GitHub rules")
struct GitHubRulesTests {
    let workspace = Workspace.ID()
    let project = Project.ID()
    let column = WorkflowColumn.ID()
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let me: Int64 = 101
    let colleague: Int64 = 202

    /// One repository for the whole test: its ID keys the target branches.
    let repository: ExternalRepository

    init() {
        repository = ExternalRepository(
            workspaceId: workspace, externalId: 9001, fullName: "clinica/site", ownerAccountId: 500, isPrivate: true,
            defaultBranch: "main", createdAt: start)
    }

    var identities: [DeveloperIdentity] {
        [
            DeveloperIdentity(
                workspaceId: workspace, externalUserId: me, login: "ana", verification: .account, createdAt: start),
            DeveloperIdentity(
                workspaceId: workspace, emailAlias: "Ana@Clinica.example", verification: .confirmed, createdAt: start),
            DeveloperIdentity(
                workspaceId: workspace, emailAlias: "antiga@exemplo.example", verification: .unverified,
                createdAt: start),
        ]
    }

    func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    func commit(
        _ sha: String, _ message: String, author: Int64?, email: String? = nil, committer: Int64? = nil,
        bot: Bool = false, at minutes: Double = 0
    ) -> RemoteCommit {
        RemoteCommit(
            sha: sha, message: message, authoredAt: at(minutes), author: RemoteActor(id: author, isBot: bot),
            authorEmail: email, committer: RemoteActor(id: committer), branch: "main")
    }

    func pull(
        _ number: Int, open: Bool = true, draft: Bool = false, merged: Bool = false, author: Int64? = nil,
        mergedBy: Int64? = nil, head: String = "feat/TASK-7-login", base: String = "main", sha: String = "aaa111",
        reviews: [RemoteReview] = [], checks: [RemoteCheck] = [], readable: Bool = true, updated: Double = 10
    ) -> RemotePull {
        RemotePull(
            id: Int64(7000 + number), number: number, title: "Login por passkey", isOpen: open, isDraft: draft,
            isMerged: merged, mergedBy: mergedBy.map { RemoteActor(id: $0) }, headRef: head, headSha: sha,
            baseRef: base, author: RemoteActor(id: author ?? me), createdAt: at(1), updatedAt: at(updated),
            reviews: reviews, checks: checks, checksReadable: readable)
    }

    func check(_ id: Int64, _ conclusion: String?, sha: String = "aaa111", at minutes: Double = 9) -> RemoteCheck {
        RemoteCheck(
            id: id, name: "testes", status: conclusion == nil ? "in_progress" : "completed", conclusion: conclusion,
            headSha: sha, updatedAt: at(minutes))
    }

    func evidence(_ batch: RemoteBatch) -> [Evidence] {
        EvidenceBuilder.evidence(from: batch, repository: repository, identities: identities)
    }

    func task(finished: Double? = nil, blocked: String? = nil) -> TaskItem {
        TaskItem(
            workspaceId: workspace, number: 7, projectId: project, columnId: column, title: "Login",
            blockedReason: blocked, createdAt: start, finishedAt: finished.map(at))
    }

    func context(
        _ items: [Evidence], _ status: SemanticStatus = .notStarted, inReview: Bool = false, unmet: Int = 0,
        manualMove: Double? = nil, finished: Double? = nil, blocked: String? = nil,
        policy: ProjectGitHubPolicy = ProjectGitHubPolicy()
    ) -> TaskEvidenceContext {
        TaskEvidenceContext(
            task: task(finished: finished, blocked: blocked), status: status, isInReview: inReview,
            unmetCriteria: unmet, lastManualMoveAt: manualMove.map(at), evidence: items,
            targetBranches: [repository.id: ["main"]], policy: policy)
    }

    func kinds(_ context: TaskEvidenceContext) -> [StatusProposal.Kind] {
        StatusRules.proposals(for: context).map(\.kind)
    }

    // MARK: Reference

    @Test("a task is cited by TASK-n in a branch, a title or a message; GitHub's own #n never counts")
    func references() {
        #expect(TaskReference.numbers(in: "feat/TASK-12-login") == [12])
        #expect(TaskReference.numbers(in: "Corrige task-7 e TASK-9.", "TASK-7 de novo") == [7, 9])
        #expect(TaskReference.numbers(in: "Fecha #12", "SUBTASK-3", "TASK-12a", nil).isEmpty)
        #expect(TaskReference.text(for: 12) == "TASK-12")
    }

    // MARK: Attribution

    @Test("authorship comes from the account GitHub linked, never from who committed or pushed")
    func authorIsNotPusher() {
        let own = AttributionRules.commit(
            author: RemoteActor(id: me), email: nil, coAuthors: [], identities: identities)
        #expect(own.0 == .own && own.1 == .accountId)
        // Written by a colleague, committed by the person: still the colleague's work.
        let pushed = evidence(
            RemoteBatch(commits: [commit("b1", "TASK-7 ajuste", author: colleague, committer: me)], readAt: start))
        #expect(pushed[0].attribution == .team)
        #expect(pushed[0].attributionBasis == .otherAccount)
    }

    @Test("bots and co-authored work are classified apart, and shared work is counted once")
    func botsAndCoAuthors() {
        let bot = AttributionRules.commit(
            author: RemoteActor(id: 9, login: "dependabot[bot]"), email: nil, coAuthors: [], identities: identities)
        #expect(bot.0 == .bot)
        let typed = AttributionRules.commit(
            author: RemoteActor(id: 9, isBot: true), email: nil, coAuthors: [], identities: identities)
        #expect(typed.0 == .bot)

        let message =
            "TASK-7 formulário\n\nCo-authored-by: Bia <bia@clinica.example>\nCo-Authored-By: Ana <101+ana@users.noreply.github.com>"
        let trailers: [String] = AttributionRules.coAuthors(in: message)
        #expect(trailers == ["bia@clinica.example", "101+ana@users.noreply.github.com"])
        let mine = AttributionRules.commit(
            author: RemoteActor(id: me), email: nil, coAuthors: ["bia@clinica.example"], identities: identities)
        #expect(mine.0 == .coauthored)
        // A colleague's commit that names the person as co-author, by the noreply address of their account.
        let shared = evidence(RemoteBatch(commits: [commit("c1", message, author: colleague)], readAt: start))
        #expect(shared.count == 1)
        #expect(shared[0].attribution == .coauthored)
    }

    @Test("an e-mail without an account is ambiguous until the person confirms it; unconfirmed aliases never count")
    func ambiguousIdentity() {
        let unknown = AttributionRules.commit(
            author: RemoteActor(), email: "alguem@fora.example", coAuthors: [], identities: identities)
        #expect(unknown.0 == .ambiguous && unknown.1 == .unlinkedEmail)
        let unconfirmed = AttributionRules.commit(
            author: RemoteActor(), email: "antiga@exemplo.example", coAuthors: [], identities: identities)
        #expect(unconfirmed.0 == .ambiguous)
        let confirmed = AttributionRules.commit(
            author: RemoteActor(), email: "ana@clinica.example", coAuthors: [], identities: identities)
        #expect(confirmed.0 == .own && confirmed.1 == .confirmedEmail)
    }

    @Test("reviewing or merging someone else's pull request is a review action, not authorship")
    func reviewAndMerge() {
        let review = RemoteReview(id: 1, state: "APPROVED", author: RemoteActor(id: me), submittedAt: at(5))
        let items = evidence(
            RemoteBatch(
                pulls: [pull(1, open: false, merged: true, author: colleague, mergedBy: me, reviews: [review])],
                readAt: start))
        let attributions: [Attribution] = items.map(\.attribution)
        #expect(attributions == [.review, .review])
        #expect(items[0].attributionBasis == .mergeAction)
        #expect(items[1].attributionBasis == .reviewAction)
        #expect(items[1].state == .approved)
    }

    @Test("adding an identity classifies stored evidence again; a correction by hand stays")
    func reclassification() {
        var item = evidence(RemoteBatch(commits: [commit("d1", "TASK-7", author: colleague)], readAt: start))[0]
        #expect(item.attribution == .team)
        let extra = DeveloperIdentity(
            workspaceId: workspace, externalUserId: colleague, verification: .confirmed, createdAt: start)
        #expect(AttributionRules.reclassified(item, identities: identities + [extra]).0 == .own)
        item.attribution = .coauthored
        item.attributionBasis = .corrected
        #expect(AttributionRules.reclassified(item, identities: identities + [extra]).0 == .coauthored)
    }

    // MARK: Evidence

    @Test("a pull request becomes evidence with its reviews and checks; only checks of the current head count")
    func pullRequestEvidence() {
        let reviews = [
            RemoteReview(id: 1, state: "CHANGES_REQUESTED", author: RemoteActor(id: colleague), submittedAt: at(4))
        ]
        let stale = check(1, "failure", sha: "old000")
        let items = evidence(
            RemoteBatch(pulls: [pull(128, reviews: reviews, checks: [stale, check(2, "success")])], readAt: at(20)))
        let found: [Evidence.Kind] = items.map(\.kind)
        #expect(found == [.pullRequest, .review, .checkRun, .checkRun])
        #expect(items[0].state == .open)
        #expect(items[0].checkSummary == .passing)
        #expect(items[0].taskNumbers == [7])
        #expect(items[1].state == .changesRequested)
        #expect(items[2].taskNumbers == [7])
        #expect(items[0].ingestedAt == at(20))
        #expect(items[0].occurredAt == at(1))
    }

    @Test("checks that are absent, running or unreadable are never read as passing")
    func checkSummaries() {
        func summary(_ checks: [RemoteCheck], readable: Bool = true) -> Evidence.CheckSummary {
            EvidenceBuilder.summary(of: pull(1, checks: checks, readable: readable))
        }
        #expect(summary([]) == .absent)
        #expect(summary([check(1, nil)]) == .pending)
        #expect(summary([check(1, "success"), check(2, "timed_out")]) == .failing)
        #expect(summary([check(1, "success")], readable: false) == .unreadable)
    }

    @Test("a replay changes nothing, an older read never replaces a newer one, a newer one keeps the identity")
    func duplicateOutOfOrderAndReplay() {
        let first = evidence(RemoteBatch(pulls: [pull(1, updated: 10)], readAt: at(11)))[0]
        let replay = evidence(RemoteBatch(pulls: [pull(1, updated: 10)], readAt: at(30)))[0]
        #expect(EvidenceBuilder.merged(stored: first, incoming: replay) == nil)

        let merged = evidence(RemoteBatch(pulls: [pull(1, open: false, merged: true, updated: 40)], readAt: at(41)))[0]
        let newer = try! #require(EvidenceBuilder.merged(stored: first, incoming: merged))
        #expect(newer.id == first.id)
        #expect(newer.state == .merged)
        #expect(newer.ingestedAt == at(11))
        // The "opened" state arrives after the "merged" one: it is older and is ignored.
        let late = evidence(RemoteBatch(pulls: [pull(1, updated: 10)], readAt: at(50)))[0]
        #expect(EvidenceBuilder.merged(stored: newer, incoming: late) == nil)
    }

    // MARK: Status rules

    @Test("a commit that cites the task suggests starting it, and nothing more")
    func commitSuggestsStart() {
        let items = evidence(RemoteBatch(commits: [commit("e1", "TASK-7 começa", author: me)], readAt: start))
        let drafts = StatusRules.proposals(for: context(items))
        #expect(drafts.map(\.kind) == [.start])
        #expect(drafts[0].trigger == .commitReferenced)
        #expect(kinds(context(items, .active)).isEmpty)
    }

    @Test("an open pull request suggests review; a draft one only suggests starting")
    func pullRequestSuggestsReview() {
        let open = evidence(RemoteBatch(pulls: [pull(1)], readAt: start))
        #expect(kinds(context(open)) == [.review])
        #expect(kinds(context(open, .active)) == [.review])
        #expect(kinds(context(open, .active, inReview: true)).isEmpty)
        let draft = evidence(RemoteBatch(pulls: [pull(1, draft: true)], readAt: start))
        #expect(kinds(context(draft)) == [.start])
        #expect(StatusRules.proposals(for: context(draft))[0].trigger == nil)
    }

    @Test("a failed check on an open pull request suggests marking the task blocked, once")
    func failedCheckSuggestsBlock() {
        let items = evidence(RemoteBatch(pulls: [pull(1, checks: [check(1, "failure")])], readAt: start))
        #expect(kinds(context(items, .active, inReview: true)) == [.block])
        #expect(kinds(context(items, .active, inReview: true, blocked: "Check falhou")).isEmpty)
    }

    @Test("a merge proposes concluding and names every gate that is not met; a merge alone proves nothing")
    func mergeProposesConclusion() {
        let bare = evidence(RemoteBatch(pulls: [pull(1, open: false, merged: true, base: "develop")], readAt: start))
        let draft = try! #require(StatusRules.proposals(for: context(bare, .active, unmet: 2)).first)
        #expect(draft.kind == .conclude)
        #expect(draft.trigger == nil)
        #expect(
            draft.missing == [
                "O merge foi para develop, que não é um branch de destino do projeto.", "Não há checks neste PR.",
                "Faltam 2 critérios de aceite.",
            ])

        let approved = RemoteReview(id: 1, state: "APPROVED", author: RemoteActor(id: colleague), submittedAt: at(4))
        let complete = evidence(
            RemoteBatch(
                pulls: [pull(1, open: false, merged: true, reviews: [approved], checks: [check(1, "success")])],
                readAt: start))
        let strict = ProjectGitHubPolicy(requiresApprovedReview: true)
        #expect(StatusRules.proposals(for: context(complete, .active, policy: strict))[0].missing.isEmpty)
        let unreviewed = evidence(
            RemoteBatch(pulls: [pull(1, open: false, merged: true, checks: [check(1, nil)])], readAt: start))
        #expect(
            StatusRules.proposals(for: context(unreviewed, .active, policy: strict))[0].missing
                == ["Há check ainda em andamento.", "Falta uma revisão aprovada."])
    }

    @Test("a pull request closed without merge is recorded and proposes nothing")
    func closedWithoutMerge() {
        let items = evidence(RemoteBatch(pulls: [pull(1, open: false)], readAt: start))
        #expect(items[0].state == .closed)
        #expect(kinds(context(items, .active)).isEmpty)
    }

    @Test("a revert or a check failing after the conclusion proposes reopening; nothing reopens by itself")
    func revertProposesReopen() {
        let work = commit("abc1234def", "TASK-7 entrega", author: me, at: 5)
        let revert = commit(
            "fff000", "Revert \"TASK-7 entrega\"\n\nThis reverts commit abc1234def.", author: me, at: 60)
        let items = evidence(RemoteBatch(commits: [work, revert], readAt: at(61)))
        #expect(items[1].revertsSha == "abc1234def")
        let drafts = StatusRules.proposals(for: context(items, .finished, finished: 30))
        #expect(drafts.map(\.kind) == [.reopen])
        #expect(drafts[0].trigger == nil)
        // The same revert read before the task was concluded says nothing about the conclusion.
        #expect(kinds(context(items, .finished, finished: 90)).isEmpty)

        let broken = evidence(
            RemoteBatch(
                pulls: [pull(1, open: false, merged: true, checks: [check(1, "failure", at: 80)], updated: 80)],
                readAt: at(81)))
        #expect(kinds(context(broken, .finished, finished: 30)) == [.reopen])
    }

    @Test("a criterion that changes after a conclusion by evidence proposes reopening, once per change")
    func criteriaChangeProposesReopen() {
        let merged = evidence(
            RemoteBatch(
                pulls: [pull(1, open: false, merged: true, checks: [check(1, "success")], updated: 20)],
                readAt: at(21)))
        var closed = context(merged, .finished, finished: 30)
        closed.evidenceConclusionAt = at(30)
        #expect(kinds(closed).isEmpty)
        // Changed before the conclusion: the conclusion already answered it.
        closed.criteriaChangedAt = at(25)
        #expect(kinds(closed).isEmpty)
        closed.criteriaChangedAt = at(40)
        let drafts = StatusRules.proposals(for: closed)
        #expect(drafts.map(\.kind) == [.reopen])
        #expect(drafts[0].trigger == nil && drafts[0].reason.contains("critérios"))
        // A later change is a new question, with its own key.
        closed.criteriaChangedAt = at(50)
        #expect(StatusRules.proposals(for: closed)[0].idempotencyKey != drafts[0].idempotencyKey)
        // Finished by hand, or moved by hand since, the task was not closed by evidence.
        var manual = closed
        manual.evidenceConclusionAt = nil
        #expect(kinds(manual).isEmpty)
        manual = closed
        manual.lastManualMoveAt = at(35)
        #expect(kinds(manual).isEmpty)
        // A rule never reopens.
        let autonomous = ProjectGitHubPolicy(mode: .autonomous)
        let rules = AutomationRule.Trigger.allCases.map {
            AutomationRule(projectId: project, trigger: $0, isEnabled: true, createdAt: start)
        }
        #expect(StatusRules.rule(for: drafts[0], among: rules, policy: autonomous) == nil)
    }

    @Test("only an edit that asks something new counts as a criteria change")
    func criteriaChange() {
        let task = TaskItem.ID()
        let old = [
            AcceptanceCriterion(taskId: task, text: "Testes passam", isMet: true, position: 0),
            AcceptanceCriterion(taskId: task, text: "Revisão de UX", position: 1),
        ]
        var new = old
        new[1].isMet = true
        #expect(!StatusRules.criteriaChanged(from: old, to: new))
        #expect(!StatusRules.criteriaChanged(from: old, to: [old[1], old[0]]))
        #expect(!StatusRules.criteriaChanged(from: old, to: [old[0]]))
        #expect(
            !StatusRules.criteriaChanged(
                from: old, to: old + [AcceptanceCriterion(taskId: task, text: " ", position: 2)]))
        new = old
        new[0].isMet = false
        #expect(StatusRules.criteriaChanged(from: old, to: new))
        new = old
        new[1].text = "Revisão de UX e acessibilidade"
        #expect(StatusRules.criteriaChanged(from: old, to: new))
        #expect(
            StatusRules.criteriaChanged(
                from: old, to: old + [AcceptanceCriterion(taskId: task, text: "Docs", position: 2)]))
    }

    @Test("without evidence, with the integration off, in observer mode or on a canceled task nothing is proposed")
    func abstains() {
        let items = evidence(RemoteBatch(pulls: [pull(1)], readAt: start))
        #expect(kinds(context([])).isEmpty)
        #expect(kinds(context(items, policy: ProjectGitHubPolicy(mode: .off))).isEmpty)
        #expect(kinds(context(items, policy: ProjectGitHubPolicy(mode: .observer))).isEmpty)
        #expect(kinds(context(items, .canceled)).isEmpty)
    }

    @Test("a card the person moved after the evidence is left alone: the later manual decision wins")
    func manualDecisionWins() {
        let items = evidence(RemoteBatch(pulls: [pull(1, updated: 10)], readAt: start))
        #expect(kinds(context(items, .notStarted, manualMove: 20)).isEmpty)
        #expect(kinds(context(items, .notStarted, manualMove: 5)) == [.review])
    }

    // MARK: Automation

    @Test("a rule applies only non-terminal changes, only when enabled, only in an autonomous project")
    func ruleGate() {
        let autonomous = ProjectGitHubPolicy(mode: .autonomous)
        let open = StatusRules.proposals(
            for: context(evidence(RemoteBatch(pulls: [pull(1)], readAt: start)), policy: autonomous))[0]
        var rule = AutomationRule(projectId: project, trigger: .pullRequestOpened, isEnabled: true, createdAt: start)
        #expect(StatusRules.rule(for: open, among: [rule], policy: autonomous)?.id == rule.id)
        #expect(StatusRules.rule(for: open, among: [rule], policy: ProjectGitHubPolicy()) == nil)
        rule.isEnabled = false
        #expect(StatusRules.rule(for: open, among: [rule], policy: autonomous) == nil)

        // Conclusion has no trigger a rule can be written for, so no rule ever covers it.
        let merged = evidence(
            RemoteBatch(pulls: [pull(1, open: false, merged: true, checks: [check(1, "success")])], readAt: start))
        let conclude = StatusRules.proposals(for: context(merged, .active, policy: autonomous))[0]
        let everything = AutomationRule.Trigger.allCases.map {
            AutomationRule(projectId: project, trigger: $0, isEnabled: true, createdAt: start)
        }
        #expect(conclude.kind == .conclude)
        #expect(StatusRules.rule(for: conclude, among: everything, policy: autonomous) == nil)
    }

    @Test("rule filters: repository, branch with a prefix, and checks that must not be failing")
    func ruleFilters() {
        let autonomous = ProjectGitHubPolicy(mode: .autonomous)
        func draft(_ checks: [RemoteCheck] = [], readable: Bool = true) -> ProposalDraft {
            let items = evidence(RemoteBatch(pulls: [pull(1, checks: checks, readable: readable)], readAt: start))
            return StatusRules.proposals(for: context(items, policy: autonomous)).first { $0.kind == .review }!
        }
        var rule = AutomationRule(
            projectId: project, trigger: .pullRequestOpened, branchPattern: "feat/*", isEnabled: true, createdAt: start)
        #expect(rule.covers(draft()))
        rule.branchPattern = "main"
        #expect(!rule.covers(draft()))
        rule.branchPattern = ""
        rule.repositoryId = ExternalRepository.ID()
        #expect(!rule.covers(draft()))
        rule.repositoryId = nil
        rule.requiresHealthyChecks = true
        #expect(rule.covers(draft([check(1, "success")])))
        #expect(!rule.covers(draft([check(1, nil)])))
        #expect(!rule.covers(draft(readable: false)))
    }

    @Test("paths of a binding: included ones must be touched, a commit only in excluded ones is not read")
    func bindingPaths() {
        var binding = RepositoryBinding(repositoryId: repository.id, projectId: project, createdAt: start)
        #expect(binding.readsFiles(["docs/a.md"]) && binding.readsFiles(nil) && binding.readsFiles([]))
        binding.excludePaths = ["/docs/", "vendor"]
        #expect(!binding.readsFiles(["docs/a.md", "vendor/lib/x.c"]))
        #expect(binding.readsFiles(["docs/a.md", "src/a.swift"]))
        #expect(binding.readsFiles(["docsite/a.md"]))
        #expect(binding.readsFiles(nil))
        binding.includePaths = ["src"]
        #expect(!binding.readsFiles(["app/a.swift"]))
        #expect(binding.readsFiles(["src/a.swift", "docs/a.md"]))
    }

    @Test("rule filter by task state: only the states named, any when none is")
    func ruleStateFilter() {
        let autonomous = ProjectGitHubPolicy(mode: .autonomous)
        let items = evidence(RemoteBatch(pulls: [pull(1)], readAt: start))
        let pending = StatusRules.proposals(for: context(items, .notStarted, policy: autonomous))[0]
        let active = StatusRules.proposals(for: context(items, .active, policy: autonomous))[0]
        #expect(pending.taskState == .pending && active.taskState == .inProgress)
        var rule = AutomationRule(projectId: project, trigger: .pullRequestOpened, isEnabled: true, createdAt: start)
        #expect(rule.covers(pending) && rule.covers(active))
        rule.taskStates = [.inProgress]
        #expect(!rule.covers(pending) && rule.covers(active))
        #expect(StatusRules.rule(for: pending, among: [rule], policy: autonomous) == nil)

        let failing = evidence(RemoteBatch(pulls: [pull(1, checks: [check(1, "failure")])], readAt: start))
        let blocked = StatusRules.proposals(for: context(failing, .active, inReview: true, policy: autonomous))
            .first { $0.kind == .block }!
        #expect(blocked.taskState == .inReview)
        let block = AutomationRule(
            projectId: project, trigger: .checkFailed, taskStates: [.inReview], isEnabled: true, createdAt: start)
        #expect(block.covers(blocked))
    }

    @Test("the preview lists what a rule would touch, even while it is off, and never the terminal changes")
    func preview() {
        let rule = AutomationRule(projectId: project, trigger: .commitReferenced, createdAt: start)
        let started = context(
            evidence(RemoteBatch(commits: [commit("e1", "TASK-7", author: me)], readAt: start)),
            policy: ProjectGitHubPolicy(mode: .observer))
        let merged = context(evidence(RemoteBatch(pulls: [pull(1, open: false, merged: true)], readAt: start)), .active)
        let touched = StatusRules.preview(rule, over: [started, merged])
        #expect(touched.map(\.kind) == [.start])
    }
}

@Test("a policy saved before automatic conclusion keeps its mode and starts with automatic conclusion off")
func legacyPolicyDecodes() throws {
    let json = #"{"mode":"autonomous","requiresPassingChecks":true,"requiresApprovedReview":false}"#
    let policy = try JSONDecoder().decode(ProjectGitHubPolicy.self, from: Data(json.utf8))
    #expect(policy.mode == .autonomous && policy.autoConclusion == .off)
}

/// A conclusion verdict of the shadow mode, with or without a label.
private func verdict(_ concludes: Bool, _ label: StatusProposal.Label?) -> StatusProposal {
    var proposal = StatusProposal(
        workspaceId: Workspace.ID(), taskId: TaskItem.ID(), kind: .conclude, reason: "PR merged", evidenceIds: [],
        expectedTaskVersion: 1, idempotencyKey: UUID().uuidString, createdAt: Date(timeIntervalSince1970: 0))
    proposal.wouldAutoConclude = concludes
    proposal.label = label
    return proposal
}

@Test("the labelled set reports precision, abstention and wrongful conclusion, and ignores unlabelled verdicts")
func autoConclusionReport() {
    let report = AutoConclusionReport([
        verdict(true, .done), verdict(true, .done), verdict(true, .done), verdict(true, .notDone),
        verdict(false, .done), verdict(false, .notDone), verdict(false, .notDone), verdict(true, nil),
    ])
    #expect(report.labeled == 7 && report.concluded == 4 && report.abstained == 3)
    #expect(report.precision == 0.75)
    #expect(report.abstentionRate == 3.0 / 7)
    // One of the three undelivered tasks would have been concluded.
    #expect(report.wrongfulCompletionRate == 1.0 / 3)
    #expect(!report.meetsThreshold)

    let empty = AutoConclusionReport([verdict(true, nil)])
    #expect(empty.precision == nil && empty.abstentionRate == nil && empty.wrongfulCompletionRate == nil)
}

@Test("the threshold is the fewest right conclusions that bound the wrong ones under the target")
func autoConclusionThreshold() {
    // 0.95^59 ≈ 0.048 ≤ 0.05 < 0.95^58 ≈ 0.051.
    #expect(AutoConclusionReport.requiredConclusions() == 59)
    #expect(AutoConclusionReport.requiredConclusions(maxWrongfulShare: 0.5, confidence: 0.75) == 2)
    #expect(AutoConclusionReport.requiredConclusions(maxWrongfulShare: 0.1, confidence: 0.95) == 29)

    let required = AutoConclusionReport.requiredConclusions()
    #expect(!AutoConclusionReport((1..<required).map { _ in verdict(true, .done) }).meetsThreshold)
    var enough = (1...required).map { _ in verdict(true, .done) }
    #expect(AutoConclusionReport(enough).meetsThreshold)
    // One wrongful conclusion fails the set however many right ones there are.
    enough[0].label = .notDone
    enough.append(verdict(true, .done))
    #expect(!AutoConclusionReport(enough).meetsThreshold)
}

@Suite("Development panel")
struct DevDashboardTests {
    let workspace = Workspace.ID()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Sao_Paulo")!
        return calendar
    }()

    func repository(_ name: String, _ id: Int64) -> ExternalRepository {
        ExternalRepository(
            workspaceId: workspace, externalId: id, fullName: name, ownerAccountId: id, isPrivate: true,
            defaultBranch: "main", createdAt: now)
    }

    func item(
        _ repository: ExternalRepository, _ kind: Evidence.Kind, daysAgo: Double, author: String = "ana",
        branch: String = "main", state: Evidence.State = .none, checks: Evidence.CheckSummary? = nil
    ) -> Evidence {
        Evidence(
            workspaceId: workspace, repositoryId: repository.id, kind: kind, externalId: UUID().uuidString,
            number: 1, title: "x", state: state, branch: branch, checkSummary: checks,
            occurredAt: now.addingTimeInterval(-daysAgo * 86400), ingestedAt: now, authorLogin: author)
    }

    @Test("filters narrow by account, client, project, branch, author and period; failures and tasks follow")
    func filters() {
        let site = repository("clinica/site", 1)
        let other = repository("outra/app", 2)
        let project = Project.ID()
        let client = ClientOrganization.ID()
        let task = TaskItem.ID()
        let commit = item(site, .commit, daysAgo: 1)
        let failing = item(
            site, .pullRequest, daysAgo: 2, author: "bia", branch: "feat/x", state: .open, checks: .failing)
        let old = item(site, .commit, daysAgo: 40)
        let elsewhere = item(other, .review, daysAgo: 0.1, author: "caio")
        var snapshot = GitHubSnapshot()
        snapshot.repositories = [site, other]
        snapshot.bindings = [RepositoryBinding(repositoryId: site.id, projectId: project, createdAt: now)]
        snapshot.projectClients = [project: client]
        snapshot.evidence = [elsewhere, commit, failing, old]
        snapshot.links = [EvidenceLink(evidenceId: commit.id, taskId: task, origin: .reference, createdAt: now)]
        snapshot.tasks = [task: GitHubTaskRef(id: task, number: 7, title: "Login", projectId: project)]

        let all = DevDashboard.build(snapshot: snapshot, filter: DevDashboardFilter(), now: now, calendar: calendar)
        #expect(all.timeline.flatMap(\.items).map(\.id) == [elsewhere.id, commit.id, failing.id])
        #expect(all.failures.map(\.id) == [failing.id])
        #expect(all.affectedTasks.map(\.number) == [7])
        #expect(all.activity.count == 30 && all.activity.map(\.count).reduce(0, +) == 3)

        func ids(_ filter: DevDashboardFilter) -> [Evidence.ID] {
            DevDashboard.evidence(in: snapshot, filter: filter, now: now, calendar: calendar).map(\.id)
        }
        #expect(ids(DevDashboardFilter(owner: "outra")) == [elsewhere.id])
        #expect(ids(DevDashboardFilter(client: client)) == [commit.id, failing.id])
        #expect(ids(DevDashboardFilter(client: ClientOrganization.ID())).isEmpty)
        #expect(ids(DevDashboardFilter(project: project, branch: "feat/x")) == [failing.id])
        #expect(ids(DevDashboardFilter(author: "ana")) == [commit.id])
        #expect(ids(DevDashboardFilter(days: 90)).contains(old.id))
    }

    @Test("a failed check run is a failure, not a timeline event; the repository filter keeps one repository")
    func checksAndRepository() {
        let site = repository("clinica/site", 1)
        let app = repository("clinica/app", 2)
        let failed = item(site, .checkRun, daysAgo: 1, state: .failure)
        let passed = item(site, .checkRun, daysAgo: 1, state: .success)
        let commit = item(app, .commit, daysAgo: 1)
        var snapshot = GitHubSnapshot()
        snapshot.repositories = [site, app]
        snapshot.evidence = [failed, passed, commit]

        let all = DevDashboard.build(snapshot: snapshot, filter: DevDashboardFilter(), now: now, calendar: calendar)
        #expect(all.failures.map(\.id) == [failed.id])
        #expect(all.timeline.flatMap(\.items).map(\.id) == [commit.id])
        let ofSite = DevDashboard.build(
            snapshot: snapshot, filter: DevDashboardFilter(repository: site.id), now: now, calendar: calendar)
        #expect(ofSite.failures.map(\.id) == [failed.id] && ofSite.timeline.isEmpty)
    }
}
