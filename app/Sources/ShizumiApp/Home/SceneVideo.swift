import AVFoundation
import ShizumiDesign
import SwiftUI

/// A landscape video in a loop, without sound and without controls. It fills its area and fades from one clip to
/// the next. Stopped, it keeps the frame it is on and decodes nothing.
struct SceneVideo: NSViewRepresentable {
    let url: URL
    let isAnimating: Bool

    func makeNSView(context: Context) -> SceneVideoView { SceneVideoView() }

    func updateNSView(_ view: SceneVideoView, context: Context) {
        view.show(url, isAnimating: isAnimating)
    }

    static func dismantleNSView(_ view: SceneVideoView, coordinator: ()) { view.stop() }
}

@MainActor
final class SceneVideoView: NSView {
    private struct Clip {
        let url: URL
        let player: AVQueuePlayer
        let layer: AVPlayerLayer
        let loading: Task<AVPlayerLooper?, Never>
    }

    /// Going from one player item to the next drops a frame or two. One item that holds the clip many times
    /// over plays through every turn without that; the looper only acts at its end, about every 13 minutes.
    private static let turns = 100
    /// How long one landscape takes to fade into the next.
    private static let transitionSeconds: TimeInterval = 4

    /// The clip on screen is the last one; the one before it stays until the fade ends.
    private var clips: [Clip] = []
    private var readiness: NSKeyValueObservation?
    private var isAnimating = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityHidden(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Clicks and scrolls belong to the Home in front.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for clip in clips { clip.layer.frame = pictureFrame }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }

    /// The picture keeps the width of the window and its right edge, so the sidebar sliding over its left part
    /// neither rescales nor shifts it. A view that only follows its own bounds jumped at the end of the slide,
    /// because SwiftUI gives an AppKit view its new size at once, not frame by frame.
    private var pictureFrame: CGRect {
        let width = max(bounds.width, window?.contentView?.bounds.width ?? 0)
        return CGRect(x: bounds.maxX - width, y: bounds.minY, width: width, height: bounds.height)
    }

    func show(_ url: URL, isAnimating: Bool) {
        self.isAnimating = isAnimating
        if clips.last?.url != url { add(url) }
        for clip in clips { isAnimating ? clip.player.play() : clip.player.pause() }
    }

    func stop() {
        readiness = nil
        for clip in clips { remove(clip) }
        clips = []
    }

    private func add(_ url: URL) {
        let player = AVQueuePlayer()
        player.isMuted = true
        // Decoration must not keep the display awake nor show up as media that is playing.
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.allowsExternalPlayback = false
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        layer.frame = pictureFrame
        layer.opacity = 0
        self.layer?.addSublayer(layer)
        let loading = Task { () -> AVPlayerLooper? in
            let asset = AVURLAsset(url: url)
            let composition = AVMutableComposition()
            guard let duration = try? await asset.load(.duration) else { return nil }
            for _ in 0..<Self.turns {
                let whole = CMTimeRange(start: .zero, duration: duration)
                guard (try? await composition.insertTimeRange(whole, of: asset, at: composition.duration)) != nil
                else { return nil }
            }
            guard !Task.isCancelled else { return nil }
            return AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: composition))
        }
        clips.append(Clip(url: url, player: player, layer: layer, loading: loading))
        // Shown only with its first frame decoded, so the change never passes through black.
        readiness = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
            guard layer.isReadyForDisplay else { return }
            MainActor.assumeIsolated { self?.reveal() }
        }
    }

    private func reveal() {
        readiness = nil
        guard let clip = clips.last else { return }
        let old = Array(clips.dropLast())
        CATransaction.begin()
        // Still, the new clip shows at once: Reduce Motion, low power and freeze all ask for that.
        CATransaction.setAnimationDuration(isAnimating && !old.isEmpty ? Self.transitionSeconds : 0)
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                for clip in old { self?.remove(clip) }
                self?.clips.removeAll { clip in old.contains { $0.layer === clip.layer } }
            }
        }
        clip.layer.opacity = 1
        CATransaction.commit()
    }

    private func remove(_ clip: Clip) {
        clip.loading.cancel()
        clip.player.pause()
        clip.player.removeAllItems()
        clip.layer.removeFromSuperlayer()
    }
}
