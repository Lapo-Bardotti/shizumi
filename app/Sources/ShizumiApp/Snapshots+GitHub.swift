import Foundation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore
import SwiftUI

/// The GitHub screens with a made-up account, repository and pull request. It exists only inside this
/// tool; nothing here talks to GitHub.
extension Snapshots {
    static func githubScenes(window: CGSize) throws -> [SnapshotScene] {
        let empty = try model { $0.completeOnboarding(preset: nil) }.github

        let database = try AppDatabase.inMemory()
        let app = try AppModel(database: database, defaults: nil)
        app.completeOnboarding(preset: nil)
        let workspace = app.workspace.id
        let now = Date()
        let context = ChangeContext(now: now, source: "snapshots")
        let site = try database.createProject(named: L("Site da clínica"), in: workspace, context: context)
        var draft = TaskDraft(title: L("Login por passkey"))
        draft.projectId = site.id
        let task = try database.createTask(draft, in: workspace, context: context)
        let remote = RemoteAccess.Repository(
            externalId: 9001, fullName: "clinica/site", ownerAccountId: 500, isPrivate: true, defaultBranch: "main")
        let access = RemoteAccess(
            userId: 101, login: "ana",
            grants: [
                RemoteAccess.Grant(
                    installationId: 77, ownerAccountId: 500, ownerLogin: "clinica", ownerType: .organization,
                    permissions: ["contents": "read", "pull_requests": "read", "checks": "read"],
                    repositories: [remote])
            ])
        let connection = try database.saveConnection(access, method: .deviceFlow, in: workspace, context: context)
        try database.markConnection(connection.id, error: nil, syncedAt: now, context: context)
        guard let repository = try database.github(for: workspace).repositories.first else {
            throw CocoaError(.featureUnsupported)
        }
        try database.setMonitored(repository.id, true)
        try database.saveBinding(
            RepositoryBinding(repositoryId: repository.id, projectId: site.id, excludePaths: ["docs"], createdAt: now),
            context: context)
        let cite = TaskReference.text(for: task.number)
        let later = now.addingTimeInterval(60)
        try database.ingest(
            RemoteBatch(
                commits: [
                    RemoteCommit(
                        sha: "a1b2c3d4e5", message: L("{1} tela de login", cite), authoredAt: later,
                        author: RemoteActor(id: 101, login: "ana"), branch: "main"),
                    RemoteCommit(
                        sha: "f6e5d4c3b2", message: L("Ajusta o rodapé"), authoredAt: later,
                        author: RemoteActor(login: "bia"), branch: "main"),
                ],
                pulls: [
                    RemotePull(
                        id: 7128, number: 128, title: L("{1} login por passkey", cite), isOpen: true, isMerged: false,
                        headRef: "feat/passkey", headSha: "a1b2c3d4e5", baseRef: "main",
                        author: RemoteActor(id: 101, login: "ana"), createdAt: later, updatedAt: later,
                        checks: [
                            RemoteCheck(
                                id: 1, name: "testes", status: "completed", conclusion: "success",
                                headSha: "a1b2c3d4e5", updatedAt: later)
                        ])
                ], readAt: later), into: repository.id, now: later)
        let github = app.github
        github.refresh()
        app.activities.inspectedTaskID = task.id
        var rule = github.draftRule(for: site.id)
        rule.name = L("PR aberto vai para revisão")
        rule.taskStates = [.inProgress]
        // The connected section with the mode on, to show its buttons; nothing is fetched here.
        let connected = try model { $0.completeOnboarding(preset: nil) }.github
        connected.isConnectedMode = true

        return [
            SnapshotScene(
                name: "github-integrations-empty", size: CGSize(width: 520, height: 560),
                view: AnyView(IntegrationsView(model: empty))),
            SnapshotScene(
                name: "github-integrations-connected", size: CGSize(width: 520, height: 640),
                view: AnyView(IntegrationsView(model: connected))),
            SnapshotScene(
                name: "github-integrations", size: CGSize(width: 520, height: 1400),
                view: AnyView(IntegrationsView(model: github))),
            SnapshotScene(
                name: "github-project", size: CGSize(width: 560, height: 1100),
                view: AnyView(ProjectIntegrationsView(model: github, projectID: site.id))),
            SnapshotScene(
                name: "github-project-sheet", size: CGSize(width: 560, height: 680),
                view: AnyView(ProjectIntegrationsSheet(model: github, projectID: site.id))),
            SnapshotScene(
                name: "github-rule", size: CGSize(width: 480, height: 620),
                view: AnyView(RuleEditor(model: github, rule: rule))),
            SnapshotScene(
                name: "github-dev-dashboard", size: CGSize(width: 760, height: 900),
                view: AnyView(DevDashboardView(model: github) { _ in })),
            SnapshotScene(
                name: "github-inspector", size: CGSize(width: 360, height: 1500),
                view: AnyView(TaskInspectorView(model: app.activities, github: github))),
        ]
    }
}
