import AppKit
import QuartzCore
import SwiftUI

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

    func makeNSView(context: Context) -> VoiceOrbView {
        let view = VoiceOrbView(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        view.configure(recording: recording)
        if recording {
            view.display(model.signal, immediately: true)
            model.orb = view
        }
        return view
    }

    func updateNSView(_ view: VoiceOrbView, context: Context) {
        view.setReduced(reduced)
    }
}

final class VoiceOrbView: NSView {
    private var dots = [CALayer]()
    private var recording = false
    private var reduced = false
    private var lastLevel: CGFloat = -1

    func configure(recording: Bool) {
        self.recording = recording
        wantsLayer = true
        for d in PillSignal.dots {
            let dot = CALayer()
            let v = min(0.96, max(0.06, 1 - d.white))
            dot.backgroundColor = recording
                ? NSColor(red: 0.10, green: 0.32 + 0.67 * v, blue: 0.19 + 0.45 * v, alpha: d.a).cgColor
                : NSColor(white: v, alpha: d.a).cgColor
            dot.bounds.size = CGSize(width: d.r * 2, height: d.r * 2)
            dot.cornerRadius = d.r
            dot.position = CGPoint(x: d.x, y: d.y)
            layer?.addSublayer(dot)
            dots.append(dot)
        }
    }

    func setReduced(_ value: Bool) {
        reduced = value
        if value { dots.forEach { $0.removeAllAnimations() } }
        if recording || value || dots.first?.animation(forKey: "pulse") != nil { return }
        // While waiting for the transcript, pulse from the centre out.
        let now = CACurrentMediaTime()
        for dot in dots {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.34
            pulse.duration = PillSignal.breathDuration
            pulse.beginTime = now + hypot(dot.position.x - 10, dot.position.y - 10) * 0.045
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            dot.add(pulse, forKey: "pulse")
        }
    }

    func display(_ signal: VoiceSignal, immediately: Bool = false) {
        guard recording else { return }
        let energy = signal.fast * 0.85 + signal.slow * 0.15
        guard immediately || abs(energy - lastLevel) > 0.012 || (energy == 0 && lastLevel != 0) else { return }
        lastLevel = energy
        updateLayers(immediately: immediately || reduced) {
            for (i, dot) in dots.enumerated() {
                if immediately { dot.removeAllAnimations() }
                let d = PillSignal.dots[i]
                let blend = CGFloat((i * 3) % 7) / 6
                let power = signal.fast * blend + signal.slow * (1 - blend)
                // A syllable opens the fast dots first, then the softer ones catch up.
                let accent = (signal.fast - signal.slow) * (blend - 0.5)
                let spread = reduced ? 1 : min(1.13, max(0.66, 0.70 + power * 0.43 + accent * 0.48))
                dot.position = CGPoint(x: 10 + (d.x - 10) * spread, y: 10 + (d.y - 10) * spread)
                dot.opacity = Float(0.52 + 0.48 * power)
                let scale = reduced ? 1 : 0.84 + power * 0.56
                dot.transform = CATransform3DMakeScale(scale, scale, 1)
            }
        }
    }
}
