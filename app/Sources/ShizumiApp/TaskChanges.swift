import Foundation
import ShizumiCore
import ShizumiStore

/// Runs changes to tasks and registers their undo as a restore of the previous state.
/// Shared by every screen that edits tasks, so undo behaves the same everywhere.
@MainActor
final class TaskChanges {
    weak var undoManager: UndoManager?
    /// Called after a change went through, so the owner reads the new state at once.
    var didChange: () -> Void = {}
    var didFail: (any Error) -> Void = { _ in }

    private let database: AppDatabase
    private let source: String
    private let now: () -> Date

    init(database: AppDatabase, source: String, now: @escaping () -> Date) {
        self.database = database
        self.source = source
        self.now = now
    }

    func context(_ source: String? = nil) -> ChangeContext {
        ChangeContext(now: now(), source: source ?? self.source)
    }

    /// `onReplay` also runs when the change is undone or redone, for records that follow the tasks.
    func perform(
        _ actionName: String, on ids: [TaskItem.ID], onReplay: (@MainActor () throws -> Void)? = nil,
        _ operation: () throws -> Void
    ) {
        do {
            let before = try database.undoState(for: ids)
            try operation()
            let after = try database.undoState(for: ids)
            didChange()
            guard before != after else { return }
            registerUndo(actionName, restoring: before, expecting: after.versions, onReplay: onReplay)
        } catch {
            didFail(error)
        }
    }

    /// Like `perform`, for an operation that may also create tasks, which it returns: undo removes them too.
    func perform(_ actionName: String, on ids: [TaskItem.ID], creating operation: () throws -> [TaskItem.ID]) {
        do {
            var before = try database.undoState(for: ids)
            let created = try operation()
            before.absent += created
            let after = try database.undoState(for: ids + created)
            didChange()
            guard before != after else { return }
            registerUndo(actionName, restoring: before, expecting: after.versions)
        } catch {
            didFail(error)
        }
    }

    /// For a change its own store call takes back once, like an approved plan: undo runs `undo`, no redo follows.
    func registerUndo(_ actionName: String, once undo: @escaping @MainActor () throws -> Void) {
        guard let undoManager else { return }
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { changes in
            MainActor.assumeIsolated {
                do {
                    try undo()
                    changes.didChange()
                } catch {
                    changes.didFail(error)
                }
            }
        }
        undoManager.setActionName(actionName)
        undoManager.endUndoGrouping()
    }

    /// For a change made elsewhere, like a creation: undo restores `state` if the tasks are still at `versions`.
    func registerUndo(
        _ actionName: String, restoring state: TaskUndoState, expecting versions: [TaskItem.ID: Int],
        onReplay: (@MainActor () throws -> Void)? = nil
    ) {
        guard let undoManager else { return }
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: self) { changes in
            MainActor.assumeIsolated {
                // Undoing goes through `perform` again, which registers the redo.
                changes.perform(actionName, on: state.ids, onReplay: onReplay) {
                    try changes.database.restore(state, expecting: versions, context: changes.context("undo"))
                    try onReplay?()
                }
            }
        }
        undoManager.setActionName(actionName)
        undoManager.endUndoGrouping()
    }
}
