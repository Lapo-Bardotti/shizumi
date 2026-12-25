import AVFoundation
import Observation
import ShizumiCore
import ShizumiStore
import SwiftUI
import os

/// Plays the interface cues and the Home ambience of the chosen collection.
/// Files missing from the app play nothing: the sets are generated and approved before they ship.
@MainActor
@Observable
public final class SoundModel {
    public var preferences: SoundPreferences {
        didSet {
            guard preferences != oldValue else { return }
            do {
                try database.saveSetting(preferences, key: Self.key, for: workspaceID)
            } catch {
                Self.log.error("sound preferences not saved: \(error.localizedDescription, privacy: .public)")
            }
            refreshAmbience()
        }
    }

    @ObservationIgnored private var effects: [String: AVAudioPlayer] = [:]
    @ObservationIgnored private var ambience: (file: String, player: AVAudioPlayer)?
    @ObservationIgnored private var ambienceStartedAt: Date?
    @ObservationIgnored private var isHomeOnScreen = false
    @ObservationIgnored private var timer: Task<Void, Never>?

    private let database: AppDatabase
    private let workspaceID: Workspace.ID
    private let resources: URL?
    private let now: () -> Date

    static let key = "sound.preferences"
    /// "Fade suave": long enough not to start or stop abruptly.
    static let fadeSeconds: TimeInterval = 1.5
    private static let log = Logger(subsystem: "app.shizumi.mac", category: "sound")

    public init(
        database: AppDatabase, workspaceID: Workspace.ID, resources: URL? = Bundle.main.resourceURL,
        now: @escaping () -> Date = Date.init
    ) {
        self.database = database
        self.workspaceID = workspaceID
        self.resources = resources
        self.now = now
        preferences = (try? database.setting(Self.key, for: workspaceID)) ?? SoundPreferences()
    }

    /// Whether every file of a collection is in the app.
    public func isInstalled(_ collection: SoundPreferences.Collection) -> Bool {
        SoundCue.allCases.allSatisfy { url($0, collection) != nil }
    }

    /// The reminder sound of the chosen collection, when interface sounds are on and installed.
    public var notificationSound: String? {
        guard preferences.effectsOn, url(.notify, preferences.collection) != nil else { return nil }
        return SoundCue.notify.fileName(in: preferences.collection)
    }

    public func play(_ cue: SoundCue) {
        guard preferences.effectsOn, cue != .ambience, !ProcessInfo.processInfo.isLowPowerModeEnabled,
            let player = player(cue)
        else { return }
        player.volume = Float(preferences.effectsVolume)
        player.currentTime = 0
        player.play()
    }

    /// The Home says when it is on screen with its window visible; each new visit restarts the timer.
    public func homeOnScreen(_ onScreen: Bool) {
        if onScreen, !isHomeOnScreen { ambienceStartedAt = now() }
        isHomeOnScreen = onScreen
        refreshAmbience()
    }

    private func refreshAmbience() {
        timer?.cancel()
        let plays = SoundCue.ambiencePlays(
            preferences, homeOnScreen: isHomeOnScreen, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
            startedAt: ambienceStartedAt, now: now())
        guard plays else {
            fadeOutAmbience()
            return
        }
        let file = SoundCue.ambience.fileName(in: preferences.collection)
        if ambience?.file != file {
            fadeOutAmbience()
            guard let url = url(.ambience, preferences.collection), let player = try? AVAudioPlayer(contentsOf: url)
            else { return }
            player.numberOfLoops = -1
            player.volume = 0
            ambience = (file, player)
        }
        guard let player = ambience?.player else { return }
        if !player.isPlaying { player.play() }
        player.setVolume(Float(preferences.ambienceVolume), fadeDuration: Self.fadeSeconds)
        if let minutes = preferences.ambienceMinutes, let start = ambienceStartedAt {
            let left = Double(minutes) * 60 - now().timeIntervalSince(start)
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(left, 0)))
                guard !Task.isCancelled else { return }
                self?.refreshAmbience()
            }
        }
    }

    private func fadeOutAmbience() {
        guard let current = ambience else { return }
        ambience = nil
        current.player.setVolume(0, fadeDuration: Self.fadeSeconds)
        Task {
            try? await Task.sleep(for: .seconds(Self.fadeSeconds))
            current.player.stop()
        }
    }

    private func player(_ cue: SoundCue) -> AVAudioPlayer? {
        let file = cue.fileName(in: preferences.collection)
        if let cached = effects[file] { return cached }
        guard let url = url(cue, preferences.collection), let player = try? AVAudioPlayer(contentsOf: url) else {
            return nil
        }
        player.prepareToPlay()
        effects[file] = player
        return player
    }

    private func url(_ cue: SoundCue, _ collection: SoundPreferences.Collection) -> URL? {
        guard let url = resources?.appending(path: cue.fileName(in: collection)),
            FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        else { return nil }
        return url
    }
}

private struct PlaySoundKey: EnvironmentKey {
    static let defaultValue: @MainActor (SoundCue) -> Void = { _ in }
}

private struct HomeOnScreenKey: EnvironmentKey {
    static let defaultValue: @MainActor (Bool) -> Void = { _ in }
}

extension EnvironmentValues {
    /// Plays an interface cue; does nothing where no sound model is attached (previews, snapshots).
    var playSound: @MainActor (SoundCue) -> Void {
        get { self[PlaySoundKey.self] }
        set { self[PlaySoundKey.self] = newValue }
    }

    /// Tells the sound model whether the Home is on screen, for the ambience.
    var homeOnScreen: @MainActor (Bool) -> Void {
        get { self[HomeOnScreenKey.self] }
        set { self[HomeOnScreenKey.self] = newValue }
    }
}
