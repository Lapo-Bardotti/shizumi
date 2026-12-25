import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// The filter menus of a task list: project, status, priority, deadline, tags and blocks. Activities and
/// Schedule show the same ones over the same `TaskFilter`.
struct TaskFilterMenus<ProjectExtra: View>: View {
    @Binding var filter: TaskFilter
    let projects: [Project]
    let tags: [String]
    /// Added at the end of the project menu.
    @ViewBuilder var projectExtra: () -> ProjectExtra

    var body: some View {
        Menu {
            ForEach(projects) { project in
                Toggle(project.name, isOn: membership(\.projectIDs, project.id))
            }
            Toggle(L("Sem projeto"), isOn: $filter.includesTasksWithoutProject)
            projectExtra()
        } label: {
            FilterChip(
                L("Projeto"), activeCount: filter.projectIDs.count + (filter.includesTasksWithoutProject ? 1 : 0))
        }

        Menu {
            ForEach(SummaryBucket.allCases, id: \.self) { bucket in
                Toggle(bucket.title, isOn: membership(\.buckets, bucket))
            }
        } label: {
            FilterChip(L("Status"), activeCount: filter.buckets.count)
        }

        Menu {
            ForEach(TaskItem.Priority.allCases, id: \.self) { priority in
                Toggle(priority.title, isOn: membership(\.priorities, priority))
            }
            Toggle(L("Sem prioridade"), isOn: $filter.includesTasksWithoutPriority)
        } label: {
            FilterChip(
                L("Prioridade"), activeCount: filter.priorities.count + (filter.includesTasksWithoutPriority ? 1 : 0))
        }

        Menu {
            Picker(L("Prazo"), selection: $filter.due) {
                Text(L("Qualquer prazo")).tag(TaskFilter.DueWindow?.none)
                ForEach(TaskFilter.DueWindow.allCases, id: \.self) { window in
                    Text(window.title).tag(TaskFilter.DueWindow?.some(window))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            FilterChip(L("Prazo"), activeCount: filter.due == nil ? 0 : 1)
        }

        if !tags.isEmpty {
            Menu {
                ForEach(tags, id: \.self) { tag in
                    Toggle(tag, isOn: membership(\.tags, tag))
                }
            } label: {
                FilterChip(L("Tags"), activeCount: filter.tags.count)
            }
        }

        Menu {
            Toggle(L("Só bloqueadas ou à espera de outra tarefa"), isOn: $filter.blockedOnly)
            Toggle(L("Só com dependências"), isOn: $filter.withDependenciesOnly)
        } label: {
            FilterChip(
                L("Bloqueios"), activeCount: (filter.blockedOnly ? 1 : 0) + (filter.withDependenciesOnly ? 1 : 0))
        }
    }

    /// A toggle that adds a value to, or removes it from, one of the filter's sets.
    private func membership<Value: Hashable>(_ keyPath: WritableKeyPath<TaskFilter, Set<Value>>, _ value: Value)
        -> Binding<Bool>
    {
        Binding(
            get: { filter[keyPath: keyPath].contains(value) },
            set: { isOn in
                if isOn {
                    filter[keyPath: keyPath].insert(value)
                } else {
                    filter[keyPath: keyPath].remove(value)
                }
            })
    }
}

extension TaskFilterMenus where ProjectExtra == EmptyView {
    init(filter: Binding<TaskFilter>, projects: [Project], tags: [String]) {
        self.init(filter: filter, projects: projects, tags: tags) { EmptyView() }
    }
}
