import SwiftUI
import AppKit
import QuartzCore

// The motion of the spray-paint identity: moving gas and looping scenes on the loading screen, and
// a neon sign with a bad contact in the About window.
//
// Core Animation plays all of it from finished pictures, so it costs the main thread nothing while
// a site starts, and it stops when nobody can see the window.

/// A loop of pictures that lie side by side on one long sheet, drawn by `scripts/generate-app-art.py`.
enum NeonSheet {
    static let frameCount = 32
    static let framesPerSecond = 24.0
    static let duration = Double(frameCount) / framesPerSecond

    /// The part of the sheet that holds one picture, in Core Animation's unit coordinates.
    static func rect(frame: Int) -> CGRect {
        CGRect(x: Double(frame) / Double(frameCount), y: 0, width: 1 / Double(frameCount), height: 1)
    }
}

/// How much light the neon sign gives over time.
///
/// Flashing light can cause seizures, so no second may hold more than three flashes (WCAG 2.3.1).
/// `NeonFlickerTests` counts them.
struct NeonFlicker: Equatable {
    struct Key: Equatable {
        let time: TimeInterval
        let light: Double
        init(_ time: TimeInterval, _ light: Double) {
            self.time = time
            self.light = light
        }
    }

    /// The whole sign except its last stroke, which has a bad contact of its own. The picture for
    /// `lastStroke` shows the complete sign, so while its light is full, nothing here can be seen.
    let sign: [Key]
    let lastStroke: [Key]

    var duration: TimeInterval { sign.last?.time ?? 0 }

    /// Plays once, when the window comes up.
    static let strike = NeonFlicker(
        sign: [.init(0, 0), .init(0.25, 0), .init(0.28, 0.85), .init(0.36, 0.1), .init(0.62, 0.1), .init(0.66, 1), .init(1.8, 1)],
        lastStroke: [.init(0, 0), .init(1, 0), .init(1.03, 0.9), .init(1.1, 0.15), .init(1.45, 0.15), .init(1.49, 1), .init(1.8, 1)])

    /// Plays again and again after ``strike``.
    static let hum = NeonFlicker(
        sign: [.init(0, 1), .init(7, 1)],
        lastStroke: [
            .init(0, 1), .init(1.6, 1), .init(1.63, 0.25), .init(1.7, 0.9), .init(1.76, 0.35), .init(1.86, 1),
            .init(4.3, 1), .init(4.33, 0.1), .init(4.62, 0.1), .init(4.65, 0.8), .init(4.7, 0.3), .init(4.8, 1), .init(7, 1),
        ])
}

/// One moving scene of the loading screen.
struct NeonLoop: NSViewRepresentable {
    /// The name of a sheet in the asset catalog; see ``NeonSheet``.
    let sheetName: String

    func makeNSView(context: Context) -> NeonLoopView { NeonLoopView(sheetName: sheetName) }

    /// A view keeps its sheet: the caller gives each sheet its own identity.
    func updateNSView(_ view: NeonLoopView, context: Context) {}
}

/// The mark in the About window. It holds still when the owner asked for less motion or fewer flashes.
struct NeonSign: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDimFlashingLights) private var dimFlashingLights

    var body: some View {
        if reduceMotion || dimFlashingLights {
            Image(decorative: "AboutArt").resizable().scaledToFill()
        } else {
            FlickeringSign().allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private struct FlickeringSign: NSViewRepresentable {
        func makeNSView(context: Context) -> NeonSignView {
            NeonSignView(pictures: ["AboutArtOff", "AboutArtPartial", "AboutArt"])
        }
        func updateNSView(_ view: NeonSignView, context: Context) {}
    }
}

/// Layers that Core Animation moves while the window can be seen.
class NeonView: NSView {
    private var isPlaying = false

    init(pictures: [String]) {
        super.init(frame: .zero)
        wantsLayer = true
        for name in pictures {
            let layer = CALayer()
            layer.contents = NSImage(named: name)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            self.layer?.addSublayer(layer)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The layers of the pictures, the lowest first.
    var pictureLayers: [CALayer] { layer?.sublayers ?? [] }

    /// Adds the animations. A subclass overrides it; ``stop()`` removes them again.
    func play() {}

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureLayers.forEach { $0.frame = bounds }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        let name = NSWindow.didChangeOcclusionStateNotification
        center.removeObserver(self, name: name, object: nil)
        if let window {
            center.addObserver(self, selector: #selector(windowOcclusionDidChange), name: name, object: window)
        }
        playWhileVisible()
    }

    @objc private func windowOcclusionDidChange(_ notification: Notification) {
        playWhileVisible()
    }

    /// Takes the animations away. What stays is what the layers show before the next ``play()``.
    func stop() {
        pictureLayers.forEach { $0.removeAllAnimations() }
    }

    /// Covers a window that is closed, minimized, on another Space or behind other windows.
    private func playWhileVisible() {
        let isVisible = window?.occlusionState.contains(.visible) ?? false
        guard isVisible != isPlaying else { return }
        isPlaying = isVisible
        if isVisible {
            play()
        } else {
            stop()
        }
    }
}

/// Plays a ``NeonSheet``.
final class NeonLoopView: NeonView {
    convenience init(sheetName: String) {
        self.init(pictures: [sheetName])
        pictureLayers.first?.contentsRect = NeonSheet.rect(frame: 0)
    }

    override func play() {
        let loop = CAKeyframeAnimation(keyPath: "contentsRect")
        loop.values = (0..<NeonSheet.frameCount).map { NSValue(rect: NeonSheet.rect(frame: $0)) }
        loop.calculationMode = .discrete
        loop.duration = NeonSheet.duration
        loop.repeatCount = .infinity
        pictureLayers.first?.add(loop, forKey: "loop")
    }
}

/// The sign with its neon off, and over it the same picture with more and more of the neon on.
/// The flicker is the opacity of the upper two.
final class NeonSignView: NeonView {
    /// The neon is off until ``play()`` runs. AppKit reports a visible window only after it is on
    /// screen, and a sign that is lit until then would add a flash of the whole picture.
    override func viewDidMoveToWindow() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureLayers.dropFirst().forEach { $0.opacity = 0 }
        CATransaction.commit()
        super.viewDidMoveToWindow()
    }

    override func play() {
        let layers = pictureLayers
        guard layers.count == 3 else { return }
        for (layer, track) in [(layers[1], \NeonFlicker.sign), (layers[2], \NeonFlicker.lastStroke)] {
            let start = layer.convertTime(CACurrentMediaTime(), from: nil)
            let strike = Self.animation(of: .strike, track: track)
            strike.beginTime = start
            // Holds its last value under `hum`, so that no dark frame can come between them.
            strike.fillMode = .forwards
            strike.isRemovedOnCompletion = false
            layer.add(strike, forKey: "strike")
            let hum = Self.animation(of: .hum, track: track)
            hum.beginTime = start + strike.duration
            hum.repeatCount = .infinity
            layer.add(hum, forKey: "hum")
        }
    }

    private static func animation(of flicker: NeonFlicker, track: KeyPath<NeonFlicker, [NeonFlicker.Key]>) -> CAKeyframeAnimation {
        let keys = flicker[keyPath: track]
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = keys.map(\.light)
        animation.keyTimes = keys.map { NSNumber(value: $0.time / flicker.duration) }
        animation.duration = flicker.duration
        return animation
    }
}
