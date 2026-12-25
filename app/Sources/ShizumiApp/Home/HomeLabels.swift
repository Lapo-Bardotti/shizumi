import ShizumiCore
import ShizumiLocalization
import SwiftUI

// Portuguese wording for the Home. Kept apart from the views so the text is reviewed in one place.

extension WeatherCondition {
    var title: String {
        switch self {
        case .clear: L("Céu claro")
        case .cloudy: L("Nublado")
        case .rain: L("Chuva")
        case .snow: L("Neve")
        case .fog: L("Neblina")
        case .storm: L("Tempestade")
        }
    }

    var systemImage: String {
        switch self {
        case .clear: "sun.max.fill"
        case .cloudy: "cloud.sun.fill"
        case .rain: "cloud.rain.fill"
        case .snow: "cloud.snow.fill"
        case .fog: "cloud.fog.fill"
        case .storm: "cloud.bolt.rain.fill"
        }
    }
}

extension GreetingLanguage {
    /// Each language by its own name, so it is found by whoever reads it.
    var title: String {
        switch self {
        case .portuguese: L("Português")
        case .english: L("English")
        }
    }
}

extension Scenery {
    var title: String {
        switch self {
        case .clear: L("Claro")
        case .cloudy: L("Nublado")
        case .rain: L("Chuva")
        case .snow: L("Neve")
        case .fog: L("Neblina")
        case .dawn: L("Amanhecer")
        case .dusk: L("Entardecer")
        case .night: L("Noite")
        case .storm: L("Tempestade")
        }
    }
}

extension MoonSky {
    /// Phase name in Portuguese, from the lit fraction and whether it grows.
    var title: String {
        switch illumination {
        case ..<0.03: L("Lua nova")
        case 0.97...: L("Lua cheia")
        case 0.47..<0.53: isWaxing ? L("Quarto crescente") : L("Quarto minguante")
        case ..<0.47: isWaxing ? L("Lua crescente") : L("Lua minguante")
        default: isWaxing ? L("Crescente gibosa") : L("Minguante gibosa")
        }
    }

    /// The caption never claims a position the scene did not compute.
    var caption: String {
        let lit = illumination.formatted(.percent.precision(.fractionLength(0)))
        return isPlaced
            ? L("{1}, {2} iluminada, na posição calculada", title, lit)
            : L("{1}, {2} iluminada, fase estilizada", title, lit)
    }
}

extension PriorityReason {
    var title: String {
        switch self {
        case .chosen: L("Escolhida por você")
        case .overdue(let days): days == 1 ? L("Atrasada há 1 dia") : L("Atrasada há {1} dias", days)
        case .dueToday: L("Vence hoje")
        case .inProgress: L("Já em andamento")
        case .plannedToday: L("Planejada para hoje")
        case .dueSoon(let days): days == 1 ? L("Vence amanhã") : L("Vence em {1} dias", days)
        case .projectTarget(let days):
            days == 0
                ? L("Meta do projeto hoje")
                : days == 1 ? L("Meta do projeto amanhã") : L("Meta do projeto em {1} dias", days)
        case .highPriority(let priority): L("Prioridade {1}", priority.title)
        }
    }

    var systemImage: String {
        switch self {
        case .chosen: "pin"
        case .overdue: "exclamationmark.circle"
        case .dueToday, .dueSoon: "calendar"
        case .inProgress: "circle.lefthalf.filled"
        case .plannedToday: "calendar.day.timeline.left"
        case .projectTarget: "scope"
        case .highPriority: "flag.fill"
        }
    }

    var tint: Color {
        switch self {
        case .overdue: .red
        case .highPriority(let priority): priority.color
        default: .szSecondary
        }
    }
}

extension InboxItem.Kind {
    var systemImage: String {
        switch self {
        case .text: "text.alignleft"
        case .url: L("link")
        case .file: "doc"
        }
    }

    var title: String {
        switch self {
        case .text: L("Texto")
        case .url: L("Link")
        case .file: L("Arquivo")
        }
    }
}

extension TodayBriefing {
    /// The briefing written without AI: counts in a sentence, nothing inferred.
    var sentence: String {
        guard open > 0 else { return L("Nenhuma tarefa aberta.") }
        var parts: [String] = []
        if inProgress > 0 { parts.append(L("{1} em andamento", inProgress)) }
        if overdue > 0 { parts.append(overdue == 1 ? L("1 atrasada") : L("{1} atrasadas", overdue)) }
        if dueToday > 0 { parts.append(dueToday == 1 ? L("1 vence hoje") : L("{1} vencem hoje", dueToday)) }
        if blocked > 0 { parts.append(blocked == 1 ? L("1 parada") : L("{1} paradas", blocked)) }
        let head = open == 1 ? L("1 tarefa aberta") : L("{1} tarefas abertas", open)
        return parts.isEmpty ? head + "." : head + ": " + parts.joined(separator: ", ") + "."
    }
}

extension ChangeSummary {
    var sentence: String {
        var parts: [String] = []
        if finished > 0 { parts.append(finished == 1 ? L("1 concluída") : L("{1} concluídas", finished)) }
        if created > 0 { parts.append(created == 1 ? L("1 criada") : L("{1} criadas", created)) }
        if moved > 0 { parts.append(moved == 1 ? L("1 mudou de etapa") : L("{1} mudaram de etapa", moved)) }
        return parts.joined(separator: ", ")
    }
}

extension HomeModel {
    /// The next block in the Schedule in words: under way, later today, or on another day.
    func commitmentLine(_ block: TimeBlock) -> String {
        guard let start = block.startsAt, let end = block.endsAt else { return title(of: block) }
        let time = { (date: Date) in date.formatted(date: .omitted, time: .shortened) }
        if start <= now(), end > now() { return L("Agora: {1}, até {2}", title(of: block), time(end)) }
        let day = Day(start, in: calendar)
        let when =
            day == today
            ? L("às {1}", time(start))
            : day == today.adding(days: 1, in: calendar)
                ? L("amanhã às {1}", time(start)) : L("{1} às {2}", ScheduleText.day(start), time(start))
        return L("Próximo no Cronograma: {1}, {2}", title(of: block), when)
    }

    /// What the scene is based on, in words. It never claims weather it does not have.
    func sceneCaption(for scene: SceneState) -> String {
        switch scene.basis {
        case .chosen:
            guard case .chosen(let scenery) = preferences.sceneMode else { return L("Cenário escolhido") }
            return ([L("Cenário escolhido: {1}", scenery.title)] + [scene.moon?.caption].compactMap { $0 })
                .joined(separator: " · ")
        case .weather:
            guard let weather else { return "" }
            var parts: [String] = []
            if let temperature = weather.temperatureCelsius {
                parts.append("\(temperature.formatted(.number.precision(.fractionLength(0)))) °C")
            }
            parts.append(weather.condition.title)
            if let moon = scene.moon { parts.append(moon.caption) }
            parts.append(L("atualizado às {1}", weather.observedAt.formatted(date: .omitted, time: .shortened)))
            return parts.joined(separator: " · ")
        case .localTime:
            if workspace.city == nil { return L("Cena pela hora local. Sem cidade para o clima.") }
            if weatherIssue == .notConfigured { return L("Cena pela hora local. Esta versão ainda não busca o clima.") }
            if weatherIssue != nil { return L("Clima indisponível agora. Cena pela hora local.") }
            return L("Cena pela hora local.")
        }
    }
}
