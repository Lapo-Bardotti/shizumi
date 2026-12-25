import Foundation
import ShizumiCore
import ShizumiLocalization
import ShizumiStore
import SwiftUI

/// The Clients destination with a made-up client. It exists only inside the snapshot tool, never in the app.
extension Snapshots {
    static func clientScenes(window: CGSize) throws -> [SnapshotScene] {
        func clients(seeded: Bool, _ configure: (ClientsModel) -> Void = { _ in }) throws -> ClientsModel {
            let app = try model { $0.completeOnboarding(preset: nil) }
            let clients = app.clients
            defer { configure(clients) }
            guard seeded else { return clients }
            let site = app.activities.createProject(named: L("Site da clínica"))
            _ = app.activities.createProject(named: L("Livro"))
            guard let site, let clinic = clients.createClient(named: L("Clínica Bem Viver")) else { return clients }
            var contact = clients.draftContact(for: clinic.id)
            contact.name = L("Marta Souza")
            contact.role = L("Coordenação")
            contact.email = "marta@exemplo.com.br"
            clients.save(contact)
            clients.link(site.id, to: clinic.id)
            var task = TaskDraft(title: L("Layout da página inicial"))
            task.projectId = site.id
            task.dueDate = Day(iso: "2026-12-18")
            app.activities.createTask(task)
            if var policy = clients.draftPolicy(for: site.id) {
                policy.allowedFields = [.projectStatus, .tasks, .activities]
                policy.includesAllTasks = true
                clients.save(policy)
            }
            if let done = clients.registerActivity(
                title: L("Ajuste do formulário de contato"), project: site.id, kind: .fix, minutes: 45)
            {
                clients.setEditorial(.draft, of: done.id)
                clients.setEditorial(.approved, of: done.id)
            }
            clients.registerActivity(title: L("Reunião de alinhamento"), project: site.id, kind: .meeting, minutes: 60)
            // A commitment that ended an hour ago: "Registrar atividade" offers it as a draft.
            let ended = Date().addingTimeInterval(-3600)
            _ = app.schedule.save(
                .timed(
                    workspaceId: app.workspace.id, kind: .commitment, title: L("Treinamento da recepção"),
                    from: ended.addingTimeInterval(-5400), to: ended, timeZoneIdentifier: TimeZone.current.identifier,
                    createdAt: Date()))
            var ana = clients.draftMembership(for: clinic.id)
            ana.name = L("Ana Lima")
            ana.email = "ana@exemplo.com.br"
            ana.projectIds = [site.id]
            clients.save(ana)
            clients.invite(ana.id)
            var rafael = clients.draftMembership(for: clinic.id)
            rafael.name = L("Rafael Costa")
            rafael.email = "rafael@exemplo.com.br"
            rafael.projectIds = [site.id]
            clients.save(rafael)
            clients.invite(rafael.id)
            // Revoked here with no portal configured: it stays pending, as it would offline.
            clients.revoke(rafael.id)
            clients.publish(site.id)
            clients.notice = nil
            return clients
        }

        func scene(_ name: String, size: CGSize? = nil, _ model: ClientsModel) -> SnapshotScene {
            SnapshotScene(name: name, size: size ?? window, view: AnyView(ClientsView(model: model)))
        }
        let forms = try clients(seeded: true)
        let site = forms.projects(of: forms.selectedClientID ?? .init()).first
        var scenes = [
            // One page per client, tall enough to show every part of it.
            scene("clients-page", size: CGSize(width: window.width, height: 1900), try clients(seeded: true)),
            scene("clients-empty", try clients(seeded: false)),
            scene(
                "clients-report-attachments", size: CGSize(width: window.width, height: 1900),
                try clients(seeded: true) { model in
                    // A made-up report with one made-up PDF, to show how a copy is listed.
                    guard let clinic = model.selectedClientID, let site = model.projects(of: clinic).first,
                        var policy = model.draftPolicy(for: site.id)
                    else { return }
                    policy.allowedFields.insert(.reports)
                    model.save(policy)
                    let day = model.day(of: Date(timeIntervalSince1970: 1_796_000_000))
                    guard
                        let report = model.draftReport(
                            for: clinic, title: L("Resumo de novembro"), from: day, through: day, projects: [site.id])
                    else { return }
                    let file = FileManager.default.temporaryDirectory.appending(path: L("Ata de alinhamento.pdf"))
                    try? Data(L("%PDF-1.4\nexemplo\n%%EOF\n").utf8).write(to: file)
                    model.attach([file], to: report.id)
                }),
            scene(
                "clients-compact", size: CGSize(width: 760, height: 560),
                try clients(seeded: true)),
        ]
        if let site, let client = forms.selectedClientID {
            scenes.append(
                SnapshotScene(
                    name: "clients-membership-form", size: CGSize(width: 460, height: 440),
                    view: AnyView(MembershipSheet(model: forms, membership: forms.draftMembership(for: client)))))
            scenes.append(
                SnapshotScene(
                    name: "log-activity", size: CGSize(width: 460, height: 560),
                    view: AnyView(LogActivitySheet(model: forms, project: site.id))))
            scenes.append(
                SnapshotScene(
                    name: "clients-preview", size: CGSize(width: 560, height: 600),
                    view: AnyView(ClientPreview(model: forms, projectID: site.id))))
            scenes.append(
                SnapshotScene(
                    name: "clients-task-choice", size: CGSize(width: 460, height: 480),
                    view: AnyView(
                        TaskChoiceSheet(
                            model: forms, projectID: site.id, member: forms.memberships(of: client).first?.id))))
            scenes.append(
                SnapshotScene(
                    name: "clients-forecast-notes", size: CGSize(width: 520, height: 520),
                    view: AnyView(ForecastNotesSheet(model: forms, projectID: site.id))))
            scenes.append(
                SnapshotScene(
                    name: "settings-portal-access", size: CGSize(width: 620, height: 560),
                    view: AnyView(PortalAccessSettings(model: forms))))
        }
        scenes += try loggedEventScenes()
        // What the portal would answer for one made-up person, as "Ver como esta pessoa" shows it.
        let answer = """
            {"client":{"name":"\(L("Clínica Bem Viver"))"},"member":{"name":"Ana Lima"},
             "overview":{"lastPublishedAt":"2026-12-04T14:30:00.000Z"},
             "projects":[{"id":"p","name":"\(L("Site da clínica"))","status":"doing"}],
             "activities":[{"id":"a","projectName":"\(L("Site da clínica"))","title":"\(L("Ajuste do formulário de contato"))",
               "occurredOn":"2026-12-03"}],
             "schedule":{"items":[{"id":"i","projectName":"\(L("Site da clínica"))","title":"\(L("Lançamento do site"))",
               "start":"2026-12-18","dateKind":"estimate","note":"\(L("Adiado: o conteúdo das páginas chegou depois."))"}]},
             "reports":[]}
            """
        if let preview = try? PortalWire.decode(WirePreview.self, from: Data(answer.utf8)) {
            scenes.append(
                SnapshotScene(
                    name: "clients-member-preview", size: CGSize(width: 560, height: 600),
                    view: AnyView(MemberPreviewSheet(preview: preview, close: {}))))
        }
        return scenes
    }

    /// A commitment with work logged from it, and "Registrar atividade" opened from it.
    private static func loggedEventScenes() throws -> [SnapshotScene] {
        let app = try model { $0.completeOnboarding(preset: nil) }
        let schedule = app.schedule
        var meeting = schedule.draftBlock(.commitment, on: schedule.today, minutes: 540..<600)
        meeting.title = L("Reunião de alinhamento")
        guard let site = app.activities.createProject(named: L("Site da clínica")),
            let clinic = app.clients.createClient(named: L("Clínica Bem Viver")), schedule.save(meeting),
            let block = schedule.snapshot.blocks.first(where: { $0.id == meeting.id }),
            var logged = app.clients.newActivity(from: block, task: nil)
        else { return [] }
        app.clients.link(site.id, to: clinic.id)
        logged.projectId = site.id
        logged.state = .done
        app.clients.register(logged)
        let draft = app.clients.newActivity(from: block, task: nil)
        return [
            SnapshotScene(
                name: "schedule-block-logged", size: CGSize(width: 460, height: 560),
                view: AnyView(BlockSheet(model: schedule, block: block, isNew: false, clients: app.clients))),
            SnapshotScene(
                name: "log-activity-from-event", size: CGSize(width: 460, height: 560),
                view: AnyView(LogActivitySheet(model: app.clients, project: nil, draft: draft))),
        ]
    }
}
