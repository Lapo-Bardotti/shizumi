import Combine
import Sparkle
import SwiftUI

/// Updates from shizumi.app through Sparkle. Only the real app checks:
/// a run with `-profile` (dev, smoke, bench) never touches the network for updates.
@MainActor
final class Updater: ObservableObject {
    private let controller: SPUStandardUpdaterController?
    @Published private(set) var canCheck = false
    @Published var checksAutomatically: Bool {
        didSet { controller?.updater.automaticallyChecksForUpdates = checksAutomatically }
    }

    init() {
        let profile = UserDefaults.standard.string(forKey: "profile")
        let hasKey = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil
        if profile == nil, hasKey {
            controller = SPUStandardUpdaterController(
                startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        } else {
            controller = nil
        }
        checksAutomatically = controller?.updater.automaticallyChecksForUpdates ?? false
        controller?.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .assign(to: &$canCheck)
    }

    var isAvailable: Bool { controller != nil }

    func checkForUpdates() { controller?.checkForUpdates(nil) }
}

/// "Procurar Atualizações…" and the automatic check, in the app menu right after "Sobre".
struct UpdateCommands: Commands {
    @ObservedObject var updater: Updater

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            if updater.isAvailable {
                Button("Procurar Atualizações…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheck)
                Toggle("Procurar Atualizações Automaticamente", isOn: $updater.checksAutomatically)
            }
        }
    }
}
