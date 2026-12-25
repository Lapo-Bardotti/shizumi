import Foundation

/// "`successor` cannot be finished before `predecessor`". The only kind is finish-to-start.
public struct TaskDependency: Hashable, Codable, Sendable {
    public var predecessorId: TaskItem.ID
    public var successorId: TaskItem.ID

    public init(predecessorId: TaskItem.ID, successorId: TaskItem.ID) {
        self.predecessorId = predecessorId
        self.successorId = successorId
    }
}

public enum DependencyError: Error, Equatable, Sendable {
    case selfDependency
    case cycle
    case duplicate
}

public enum DependencyGraph {
    /// Refuses an edge that points a task at itself, repeats one, or closes a loop.
    public static func validate(adding edge: TaskDependency, to existing: [TaskDependency]) throws(DependencyError) {
        guard edge.predecessorId != edge.successorId else { throw .selfDependency }
        guard !existing.contains(edge) else { throw .duplicate }

        // A loop appears when the new predecessor can already be reached from the new successor.
        let successors = Dictionary(grouping: existing, by: \.predecessorId).mapValues { $0.map(\.successorId) }
        var pending = [edge.successorId]
        var seen: Set<TaskItem.ID> = []
        while let current = pending.popLast() {
            if current == edge.predecessorId { throw .cycle }
            guard seen.insert(current).inserted else { continue }
            pending.append(contentsOf: successors[current] ?? [])
        }
    }
}
