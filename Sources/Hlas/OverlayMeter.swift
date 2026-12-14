import AppKit
import QuartzCore
import SwiftUI
import ThinkingOrbsKit

/// Samples arrive at about 20 Hz. Only the new bar and a single translation
/// change per sample. Core Animation interpolates at the display's own rate.
struct OverlayMeter: NSViewRepresentable {
    let model: OverlayModel
    let reduced: Bool

    func makeNSView(context: Context) -> MeterView {
        let view = MeterView()
        view.configure(levels: model.levels)
        model.meter = view
        return view
    }

    func updateNSView(_ view: MeterView, context: Context) {
        view.reduced = reduced
    }
}

final class MeterView: NSView {
    private let strip = CALayer()
    private var bars = [CALayer]()
    var reduced = false {
        didSet {
            if reduced { strip.removeAllAnimations(); bars.forEach { $0.removeAllAnimations() } }
        }
    }

    func configure(levels: [Float]) {
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(strip)
        for (i, level) in levels.enumerated() {
            let bar = CALayer()
            bar.backgroundColor = NSColor(DS.brand).cgColor
            bar.cornerRadius = 1.25
            bar.bounds.size = CGSize(width: 2.5, height: height(level))
            bar.position = CGPoint(x: 1.25 + 5 * CGFloat(i), y: 12)
            strip.addSublayer(bar)
            bars.append(bar)
        }
    }

    private func height(_ level: Float) -> CGFloat { max(3, CGFloat(level) * 22) }

    func push(_ level: Float) {
        guard !bars.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let bar = bars.removeFirst()
        bars.append(bar)
        for (i, item) in bars.enumerated() {
            item.position.x = 1.25 + 5 * CGFloat(i)
        }
        bar.bounds.size.height = height(level)
        if !reduced {
            let slide = CABasicAnimation(keyPath: "transform.translation.x")
            slide.fromValue = 5
            slide.toValue = 0
            slide.duration = 0.05
            slide.timingFunction = CAMediaTimingFunction(name: .linear)
            strip.add(slide, forKey: "scroll")
            let grow = CABasicAnimation(keyPath: "bounds.size.height")
            grow.fromValue = 3
            grow.toValue = bar.bounds.height
            grow.duration = 0.05
            grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
            bar.add(grow, forKey: "grow")
        }
        CATransaction.commit()
    }
}

/// Rasterize the 20 pt dot pattern once per state. Animate the texture on
/// the compositor instead of re-evaluating every point on the main thread.
struct OverlayOrb: NSViewRepresentable {
    let recording: Bool
    let reduced: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        view.wantsLayer = true
        let dot = CALayer()
        dot.frame = view.bounds
        dot.contentsScale = 2
        dot.contents = Self.texture(recording)
        if recording {
            dot.shadowColor = NSColor(DS.brand).cgColor
            dot.shadowRadius = 3
            dot.shadowOffset = .zero
            dot.shadowOpacity = 0.48
        }
        view.layer?.addSublayer(dot)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let dot = view.layer?.sublayers?.first else { return }
        if reduced { dot.removeAllAnimations(); return }
        guard dot.animation(forKey: "spin") == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = 2 * Double.pi
        spin.duration = PillSignal.spinDuration
        spin.repeatCount = .infinity
        spin.timingFunction = CAMediaTimingFunction(name: .linear)
        dot.add(spin, forKey: "spin")
        let breath = CABasicAnimation(keyPath: "transform.scale")
        breath.fromValue = PillSignal.small
        breath.toValue = PillSignal.large
        breath.duration = PillSignal.breathDuration
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        dot.add(breath, forKey: "breathe")
    }

    private static func texture(_ recording: Bool) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: 2, y: 2)
        for d in PillSignal.dots {
            let v = min(0.96, max(0.06, 1 - d.white))
            if recording {
                ctx.setFillColor(red: 0.14, green: 0.14 + 0.85 * v, blue: 0.14 + 0.5 * v, alpha: d.a)
            } else {
                ctx.setFillColor(gray: v, alpha: d.a)
            }
            ctx.fillEllipse(in: CGRect(x: d.x - d.r, y: d.y - d.r, width: d.r * 2, height: d.r * 2))
        }
        return ctx.makeImage()
    }
}
