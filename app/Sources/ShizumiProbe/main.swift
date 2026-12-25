import Foundation
import ShizumiCore
import ShizumiStore

// Test and benchmark helper. It never opens a window.
//
// Durability probe ("Operações"): opens the database at the given path the way the app does, writes
// one task through the app's own write path, says so once the write returned, and then waits to be killed.
//   ShizumiProbe <database path> <task title>
//
// Benchmark seed (reference set, used by scripts/checks/bench-launch.sh): fills a new database with projects
// and tasks through the app's own write path and marks onboarding done, so launch shows the real Home.
//   ShizumiProbe seed <database path> <tasks> <projects>
let arguments = CommandLine.arguments
if arguments.count == 5, arguments[1] == "seed", let tasks = Int(arguments[3]), let projects = Int(arguments[4]),
    projects > 0
{
    let database = try AppDatabase.open(at: URL(filePath: arguments[2]))
    var workspace = try database.loadOrCreateWorkspace(now: .now)
    workspace.onboardingCompletedAt = .now
    try database.save(workspace)
    let context = ChangeContext(now: .now, source: "bench")
    let words = ["relatório", "contrato", "layout", "revisão", "orçamento", "reunião", "entrega", "pesquisa"]
    let created = try (0..<projects).map {
        try database.createProject(named: "Projeto \($0)", in: workspace.id, context: context)
    }
    for index in 0..<tasks {
        var draft = TaskDraft(title: "\(words[index % words.count]) \(index)")
        draft.details = words[(index / 8) % words.count]
        draft.projectId = created[index % projects].id
        _ = try database.createTask(draft, in: workspace.id, context: context)
    }
    print("seeded \(tasks) tasks in \(projects) projects")
    exit(0)
}
guard arguments.count == 3 else {
    FileHandle.standardError.write(
        Data("usage: ShizumiProbe <database path> <task title> | ShizumiProbe seed <path> <tasks> <projects>\n".utf8))
    exit(2)
}
let database = try AppDatabase.open(at: URL(filePath: arguments[1]))
let workspace = try database.loadOrCreateWorkspace(now: .now)
let task = try database.createTask(
    TaskDraft(title: arguments[2]), in: workspace.id, context: ChangeContext(now: .now, source: "probe"))
print("confirmed \(task.id)")
fflush(stdout)
while true { sleep(60) }
