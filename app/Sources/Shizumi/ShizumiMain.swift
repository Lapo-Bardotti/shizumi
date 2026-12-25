import ShizumiApp
import SwiftUI

@main
struct ShizumiMain: App {
    @StateObject private var updater = Updater()

    var body: some Scene {
        ShizumiScenes()
            .commands { UpdateCommands(updater: updater) }
    }
}
