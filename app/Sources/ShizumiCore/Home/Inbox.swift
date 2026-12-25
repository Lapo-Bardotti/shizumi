import Foundation
import ShizumiLocalization

/// Something captured without deciding where it belongs. It is not a task until triaged.
public struct InboxItem: Identifiable, Equatable, Codable, Sendable {
    public typealias ID = Identifier<InboxItem>

    public enum Kind: String, Codable, Sendable {
        case text, url, file
    }

    public enum State: String, Codable, Sendable {
        case pending, converted, discarded
    }

    public var id: ID
    public var workspaceId: Workspace.ID
    public var kind: Kind
    /// The captured text, the address, or the file name.
    public var text: String
    /// Name of the copy kept in the data folder, for files.
    public var storedFileName: String?
    public var state: State
    /// The task this item became. Converting twice returns the same task.
    public var taskId: TaskItem.ID?
    public var createdAt: Date
    public var triagedAt: Date?

    public init(
        id: ID = ID(), workspaceId: Workspace.ID, kind: Kind, text: String, storedFileName: String? = nil,
        state: State = .pending, taskId: TaskItem.ID? = nil, createdAt: Date, triagedAt: Date? = nil
    ) {
        self.id = id
        self.workspaceId = workspaceId
        self.kind = kind
        self.text = text
        self.storedFileName = storedFileName
        self.state = state
        self.taskId = taskId
        self.createdAt = createdAt
        self.triagedAt = triagedAt
    }

    /// A lone web address is a link; anything else is text.
    public static func kind(of text: String) -> Kind {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed),
            let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host() != nil
        else { return .text }
        return .url
    }

    /// Starting title for the task, editable during triage: the first line, kept short.
    public var suggestedTitle: String {
        switch kind {
        case .file:
            return (text as NSString).deletingPathExtension
        case .url, .text:
            let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return String(firstLine.trimmingCharacters(in: .whitespaces).prefix(120))
        }
    }

    /// What goes in the task description so the original capture is not lost.
    public var suggestedDetails: String {
        switch kind {
        case .url: text
        case .file: L("Arquivo: {1}", text)
        case .text: text.contains(where: \.isNewline) || text.count > 120 ? text : ""
        }
    }
}
