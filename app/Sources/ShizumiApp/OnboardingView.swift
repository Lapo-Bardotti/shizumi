import ShizumiCore
import ShizumiDesign
import ShizumiLocalization
import SwiftUI

/// First launch. Everything is optional and nothing here blocks creating the first task.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var city = ""
    @State private var appearance = Appearance.system
    @State private var aiMode = AIMode.off
    @State private var preset = NavigationPreset.essential

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text(L("Um lugar tranquilo para pensar, organizar e executar."))
                    .font(.szGreeting)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L("Nada aqui é obrigatório. Tudo pode ser mudado depois em Configurações."))
                    .font(.szBody)
                    .foregroundStyle(.szSecondary)
            }

            Form {
                TextField(L("Como prefere ser chamado"), text: $name, prompt: Text(L("Opcional")))
                TextField(text: $city, prompt: Text(L("Opcional"))) {
                    Text(L("Cidade para o clima"))
                    Text(L("O nome da cidade vai para o serviço Open-Meteo. Vazio, nada é enviado."))
                }
                SZSelect(L("Aparência"), selection: $appearance, value: Text(appearance.title)) {
                    ForEach(Appearance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                SZSelect(L("IA"), selection: $aiMode, value: Text(aiMode.title)) {
                    ForEach(AIMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                SZSelect(L("Sidebar"), selection: $preset, value: Text(preset.title)) {
                    ForEach(NavigationPreset.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            .szForm()
            .frame(minHeight: 285)

            HStack {
                Button(L("Pular")) { model.completeOnboarding(preset: nil) }
                Spacer()
                Button(L("Começar")) { finish() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.xxl)
        .frame(width: 520).szSurface()
    }

    private func finish() {
        model.updateWorkspace {
            $0.treatmentName = name.trimmedOrNil
            $0.city = city.trimmedOrNil
            $0.appearance = appearance
            $0.languageCode = AppLanguage.current.rawValue
            $0.aiMode = aiMode
        }
        model.completeOnboarding(preset: preset)
    }
}

extension String {
    /// Empty and whitespace-only text is stored as "no value", never as an empty string.
    var trimmedOrNil: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
