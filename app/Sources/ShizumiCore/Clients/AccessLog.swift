import Foundation
import ShizumiLocalization

/// One line of the Accesses tab: what happened, when, to whom and in which projects.
/// "Último acesso" and "abriu" are technical observations, not proof that anything was read.
public struct AccessLogLine: Identifiable, Equatable, Sendable {
    public var id: String
    public var at: Date
    public var log: WireEvent.Log
    /// Public id of the person's access, when the line is about one.
    public var person: String?
    /// Public ids of the projects the line is about. Empty when it is about none in particular.
    public var projects: Set<String>
    public var text: String
    public var isRefusal: Bool
}

/// What the Mac knows about the public ids the portal logs: who and which projects each one is about,
/// and what to call it. Built from its own records; the portal never sends names back.
public struct AccessLogIndex: Equatable, Sendable {
    public struct Subject: Equatable, Sendable {
        public var name: String?
        public var person: String?
        public var projects: Set<String>

        public init(name: String? = nil, person: String? = nil, projects: Set<String> = []) {
            self.name = name
            self.person = person
            self.projects = projects
        }
    }

    public var subjects: [String: Subject]

    public init(subjects: [String: Subject] = [:]) {
        self.subjects = subjects
    }
}

public enum AccessLog {
    /// Both logs as one list, newest first.
    public static func lines(access: [WireEvent], admin: [WireEvent], index: AccessLogIndex) -> [AccessLogLine] {
        (access.map { line(access: $0, index: index) } + admin.map { line(admin: $0, index: index) })
            .sorted { ($0.at, $0.id) > ($1.at, $1.id) }
    }

    /// Lines of one person, of one project, or both. Nil keeps everything on that side.
    public static func filter(_ lines: [AccessLogLine], person: String?, project: String?) -> [AccessLogLine] {
        lines.filter { line in
            (person == nil || line.person == person) && (project == nil || line.projects.contains(project!))
        }
    }

    static func line(access event: WireEvent, index: AccessLogIndex) -> AccessLogLine {
        let parts = (event.resource ?? "").split(separator: ":", maxSplits: 1).map(String.init)
        let subject = parts.count == 2 ? index.subjects[parts[1]] : nil
        let what: String =
            switch event.action {
            case "sign_in": L("Entrou no portal")
            case "accept_invitation": L("Aceitou o convite")
            case "denied": L("Teve o acesso negado")
            default:
                switch parts.first {
                case "projeto": L("Abriu o projeto {1}", subject?.name ?? L("removido"))
                case "relatorio": L("Abriu o relatório {1}", subject?.name ?? L("removido"))
                case "anexo": L("Baixou um anexo de relatório")
                case "inicio": L("Abriu o Início")
                case "atividades": L("Abriu Atividades")
                case "projetos": L("Abriu Projetos")
                case "cronograma": L("Abriu o Cronograma")
                case "relatorios": L("Abriu Relatórios")
                case "conta": L("Abriu Conta")
                default: L("Abriu uma página")
                }
            }
        return AccessLogLine(
            id: "access-\(event.id)", at: event.at, log: .access, person: event.membershipId,
            projects: subject?.projects ?? [], text: what, isRefusal: event.result != "ok")
    }

    static func line(admin event: WireEvent, index: AccessLogIndex) -> AccessLogLine {
        let subject = event.resource.flatMap { index.subjects[$0] }
        let kind = event.action.split(separator: ":").last.map(String.init) ?? ""
        let verb = event.action.split(separator: ":").first.map(String.init) ?? ""
        let state = event.result.hasPrefix("applied:") ? String(event.result.dropFirst("applied:".count)) : ""
        let noun: String =
            switch kind {
            case "client": L("cliente")
            case "project": L("projeto")
            case "task": L("tarefa")
            case "activity": L("atividade")
            case "scheduleItem": L("item do cronograma")
            case "dependency": L("dependência")
            case "report": L("relatório")
            case "membership": L("acesso")
            case "invitation": L("convite")
            default: "item"
            }
        var text: String =
            switch (verb, kind, state) {
            case ("console", _, _):
                kind == "revoke" ? L("Acesso revogado pelo console") : L("Acesso suspenso pelo console")
            case ("invite", _, _): L("Convite enviado")
            case ("withdraw", _, _): L("Retirada de {1}", noun)
            case (_, "membership", "revoked"): L("Acesso revogado")
            case (_, "membership", "suspended"): L("Acesso suspenso")
            case (_, "membership", _): L("Acesso e permissões atualizados")
            default: L("Publicação de {1}", noun)
            }
        if let name = subject?.name { text += ": \(name)" }
        let refused = event.result.hasPrefix("refused")
        if refused { text = L("Recusado pelo portal ({1}): ", event.result.dropFirst("refused:".count)) + text }
        return AccessLogLine(
            id: "admin-\(event.id)", at: event.at, log: .admin, person: subject?.person,
            projects: subject?.projects ?? [], text: text, isRefusal: refused)
    }
}
