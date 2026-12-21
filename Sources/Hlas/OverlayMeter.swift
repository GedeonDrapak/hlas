import AppKit
import QuartzCore
import SwiftUI
import ThinkingOrbsKit

/// The recorder reports one peak, not a spectrum. Blend fast and sustained
/// energy for each fixed column without moving a sample through the meter.
struct VoiceSignal {
    private static let profile: [CGFloat] = [
        0.26, 0.43, 0.34, 0.58, 0.72, 0.48, 0.62, 0.88, 0.73, 0.56, 0.82, 1,
        0.94, 0.67, 0.79, 0.58, 0.87, 0.69, 0.45, 0.62, 0.51, 0.36, 0.42, 0.24
    ]
    static let count = profile.count
    private(set) var fast: CGFloat = 0
    private(set) var slow: CGFloat = 0

    mutating func push(_ sample: Float) {
        let input = CGFloat(sample.isFinite ? min(1, max(0, sample)) : 0)
        let level = max(0, (input - 0.025) / 0.975).squareRoot()
        fast += (level - fast) * (level > fast ? 0.88 : 0.48)
        slow += (level - slow) * (level > slow ? 0.42 : 0.28)
        if fast < 0.004 { fast = 0 }
        if slow < 0.004 { slow = 0 }
    }

    func height(at index: Int) -> CGFloat {
        let weight = CGFloat((index * 7) % 11) / 10
        let peak = fast * weight + slow * (1 - weight)
        return 3 + 19 * min(1, peak * Self.profile[index] + max(0, fast - slow) * weight * 0.38)
    }
}

private func updateLayers(immediately: Bool, _ changes: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(immediately)
    CATransaction.setAnimationDuration(0.065)
    CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
    changes()
    CATransaction.commit()
}

struct OverlayMeter: NSViewRepresentable {
    let model: OverlayModel
    let reduced: Bool

    func makeNSView(context: Context) -> MeterView {
        let view = MeterView()
        view.configure()
        view.display(model.signal, immediately: true)
        model.meter = view
        return view
    }

    func updateNSView(_ view: MeterView, context: Context) {
        view.reduced = reduced
    }
}

final class MeterView: NSView {
    private var bars = [CALayer]()
    var reduced = false {
        didSet { if reduced { bars.forEach { $0.removeAllAnimations() } } }
    }

    func configure() {
        wantsLayer = true
        let color = NSColor(DS.brand).cgColor
        for i in 0..<VoiceSignal.count {
            let bar = CALayer()
            bar.backgroundColor = color
            bar.cornerRadius = 1.25
            bar.bounds.size = CGSize(width: 2.5, height: 3)
            bar.position = CGPoint(x: 2.5 + 5 * CGFloat(i), y: 12)
            layer?.addSublayer(bar)
            bars.append(bar)
        }
    }

    func display(_ signal: VoiceSignal, immediately: Bool = false) {
        updateLayers(immediately: immediately || reduced) {
            for (i, bar) in bars.enumerated() {
                let height = signal.height(at: i)
                if immediately { bar.removeAllAnimations() }
                if abs(height - bar.bounds.height) > 0.12 || height == 3 && bar.bounds.height != 3 {
                    bar.bounds.size.height = height
                }
            }
        }
    }
}

struct OverlayOrb: NSViewRepresentable {
    let model: OverlayModel
    let recording: Bool
    let reduced: Bool
    var preparing = false

    func makeNSView(context: Context) -> VoiceOrbView {
        let view = VoiceOrbView(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        view.configure(recording: recording)
        if recording {
            view.display(model.signal, immediately: true)
            if !reduced { view.prepareGlobe() }
            model.orb = view
        }
        return view
    }

    func updateNSView(_ view: VoiceOrbView, context: Context) {
        view.setReduced(reduced)
        if recording && !preparing { view.openRing() }
    }
}

final class VoiceOrbView: NSView {
    private let rotor = CALayer()
    private var dots = [CALayer]()
    private var recording = false
    private var reduced = false
    private var lastLevel: CGFloat = -1
    private var globe: CALayer?
    private static let sphere = orbFrame(state: .searching, size: .px20, t: 0.8).dots

    // The globe and ring share a rotating coordinate space so points
    // land smoothly even when microphone startup takes longer.
    func prepareGlobe() {
        guard recording, !reduced, globe == nil else { return }
        let group = CALayer()
        group.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        let tint = NSColor(DS.brand).cgColor
        updateLayers(immediately: true) {
            for d in Self.sphere {
                let point = CALayer()
                let radius = min(1.05, max(0.45, d.r))
                point.bounds.size = CGSize(width: radius * 2, height: radius * 2)
                point.cornerRadius = radius
                point.position = CGPoint(x: d.x, y: d.y)
                point.backgroundColor = tint
                point.opacity = Float(0.32 + 0.68 * (d.z + 1) / 2)
                group.addSublayer(point)
            }
            rotor.addSublayer(group)
            dots.forEach { $0.isHidden = true }
        }
        globe = group
    }

    func openRing() {
        guard let group = globe else { return }
        globe = nil
        let curve = CAMediaTimingFunction(controlPoints: 0.32, 0, 0.18, 1)
        let duration = 0.38
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { group.removeFromSuperlayer() }
        for dot in dots {
            dot.isHidden = false
            guard !reduced else { continue }
            let appear = CABasicAnimation(keyPath: "opacity")
            appear.isAdditive = true
            appear.fromValue = -1
            appear.toValue = 0
            appear.duration = duration
            appear.timingFunction = curve
            dot.add(appear, forKey: "reveal")
        }
        if !reduced {
            for point in group.sublayers ?? [] {
                let start = point.position
                guard let target = dots.min(by: {
                    hypot($0.position.x - start.x, $0.position.y - start.y) <
                    hypot($1.position.x - start.x, $1.position.y - start.y)
                }) else { continue }
                let move = CABasicAnimation(keyPath: "position")
                move.fromValue = start
                move.toValue = target.position
                move.duration = duration
                move.timingFunction = curve
                point.position = target.position
                point.add(move, forKey: "gather")
            }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = duration
            fade.timingFunction = curve
            group.add(fade, forKey: "fade")
        }
        group.opacity = 0
        CATransaction.commit()
    }

    func configure(recording: Bool) {
        self.recording = recording
        wantsLayer = true
        rotor.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
        layer?.addSublayer(rotor)
        for d in PillSignal.dots {
            let dot = CALayer()
            let v = min(0.96, max(0.06, 1 - d.white))
            dot.backgroundColor = recording
                ? NSColor(red: 0.10, green: 0.32 + 0.67 * v, blue: 0.19 + 0.45 * v, alpha: d.a).cgColor
                : NSColor(white: v, alpha: d.a).cgColor
            dot.bounds.size = CGSize(width: d.r * 2, height: d.r * 2)
            dot.cornerRadius = d.r
            dot.position = CGPoint(x: d.x, y: d.y)
            rotor.addSublayer(dot)
            dots.append(dot)
        }
    }

    func setReduced(_ value: Bool) {
        reduced = value
        if value {
            rotor.removeAllAnimations()
            openRing()
            dots.forEach { $0.removeAllAnimations() }
            return
        }
        guard rotor.animation(forKey: "orbit") == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = 2 * Double.pi
        spin.duration = recording ? 15 : 10
        spin.repeatCount = .infinity
        spin.timingFunction = CAMediaTimingFunction(name: .linear)
        rotor.add(spin, forKey: "orbit")

        // The compositor samples closed loops. Additive offsets leave the
        // live voice envelope in charge of the underlying position and size.
        let now = CACurrentMediaTime()
        for (i, dot) in dots.enumerated() {
            let d = PillSignal.dots[i]
            let angle = atan2(d.y - 10, d.x - 10)
            let phase = Double(i) * 2.39996323
            let drift = CAKeyframeAnimation(keyPath: "position")
            drift.isAdditive = true
            drift.values = (0...24).map { frame -> NSValue in
                let t = Double(frame) * .pi / 12
                let radial = 0.68 * sin(t + phase) + 0.24 * cos(2 * t - phase)
                let tangent = 0.36 * sin(t * 2 + phase)
                return NSValue(point: NSPoint(x: radial * cos(angle) - tangent * sin(angle),
                                               y: radial * sin(angle) + tangent * cos(angle)))
            }
            drift.duration = 2.2 + Double((i * 3) % 7) * 0.23
            drift.repeatCount = .infinity
            dot.add(drift, forKey: "drift")

            // A soft travelling highlight, phase locked to the ring.
            let light = CAKeyframeAnimation(keyPath: "opacity")
            light.isAdditive = true
            light.values = recording ? [0.23, 0.06, -0.13, -0.05, 0.23] : [0, -0.25, -0.62, -0.44, 0]
            light.keyTimes = [0, 0.14, 0.49, 0.80, 1]
            light.duration = recording ? 3.2 : 1.9
            light.beginTime = now - (angle + .pi) / (2 * .pi) * light.duration
            light.repeatCount = .infinity
            dot.add(light, forKey: "light")
        }
    }

    func display(_ signal: VoiceSignal, immediately: Bool = false) {
        guard recording else { return }
        let energy = signal.fast * 0.85 + signal.slow * 0.15
        guard immediately || abs(energy - lastLevel) > 0.012 || (energy == 0 && lastLevel != 0) else { return }
        lastLevel = energy
        updateLayers(immediately: immediately || reduced) {
            for (i, dot) in dots.enumerated() {
                if immediately { dot.removeAnimation(forKey: "reveal") }
                let d = PillSignal.dots[i]
                let blend = CGFloat((i * 3) % 7) / 6
                let power = signal.fast * blend + signal.slow * (1 - blend)
                // A syllable opens the fast dots first, then the softer ones catch up.
                let accent = (signal.fast - signal.slow) * (blend - 0.5)
                let spread = reduced ? 1 : min(1.08, max(0.65, 0.70 + power * 0.38 + accent * 0.78))
                dot.position = CGPoint(x: 10 + (d.x - 10) * spread, y: 10 + (d.y - 10) * spread)
                dot.opacity = Float(0.52 + 0.48 * power)
                let scale = reduced ? 1 : 0.84 + power * 0.56
                dot.transform = CATransform3DMakeScale(scale, scale, 1)
            }
        }
    }
}
