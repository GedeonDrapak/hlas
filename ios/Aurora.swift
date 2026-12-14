import SwiftUI
import ThinkingOrbsKit

/// Static contours sit behind the live signal. Only the small sphere needs
/// a clock. Pause it outside the foreground.
struct Aurora: View {
    let active: Bool
    var body: some View {
        ZStack {
            Palette.ink
            EllipticalGradient(colors: [Palette.green.opacity(active ? 0.26 : 0.14), .clear],
                               center: UnitPoint(x: 0.87, y: 0.04), endRadiusFraction: 0.62)
            Canvas { ctx, size in
                let h = min(size.width * 1.15, size.height * 0.57)
                for j in 0..<62 {
                    let v = Double(j) / 61
                    var contour = Path()
                    for i in 0...100 {
                        let u = Double(i) / 100
                        let ridge = 0.13 * sin(5.2*u + v*2) + 0.05 * sin(10*u - v*1.7)
                        let y = h * (0.13 + v*0.68 + ridge + 0.12*cos(u*3.1 + v*4))
                        let p = CGPoint(x: size.width*u, y: y)
                        if i == 0 { contour.move(to: p) } else { contour.addLine(to: p) }
                    }
                    let opacity = pow(sin(.pi*v), 2) * (j.isMultiple(of: 9) ? 0.56 : 0.26)
                    ctx.stroke(contour, with: .linearGradient(Gradient(colors: [
                        Palette.green.opacity(opacity), .clear, Palette.green.opacity(opacity)
                    ]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)), lineWidth: 0.7)
                }
                for x in stride(from: 12.0, to: size.width, by: 18) {
                    for y in stride(from: 12.0, to: h, by: 18) {
                        ctx.fill(Path(ellipseIn: CGRect(x:x,y:y,width:1.4,height:1.4)),
                                 with: .color(Palette.green.opacity(0.35 * (1-y/h))))
                    }
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct SignalGlobe: View {
    let recording: Bool
    let level: () -> Float
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var motion = SignalMotion()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: phase != .active)) { clock in
            let time = clock.date.timeIntervalSinceReferenceDate
            let progress = reduced ? (recording ? 1.0 : 0.0) : motion.progress(time)
            let pose = motion.pose(reduced ? 0 : time)
            let volume = Double(level())
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let scale = min(1.0, size.width / 264)
                context.translateBy(x: center.x, y: center.y)
                context.scaleBy(x: scale, y: scale)
                let glow = Palette.green.opacity(0.14 - 0.06 * progress)
                let halo = CGRect(x: -130, y: -106, width: 260, height: 212)
                context.fill(Path(ellipseIn: halo), with: .radialGradient(Gradient(colors: [glow, .clear]),
                    center: .zero, startRadius: 0, endRadius: 106))
                let count = PillSignal.dots.count
                let bars = 24
                let spread = progress * progress * (3 - 2 * progress)
                let flatten = 1 - pow(1 - progress, 3)
                let c = cos(pose.angle), s = sin(pose.angle)
                for (i,d) in PillSignal.dots.enumerated() {
                    let rank = motion.slots[i]
                    let slot = rank * bars / count
                    // Several depth layers project to each visible dot.
                    // Paint each finished bar only once.
                    if progress == 1 && rank > 0 && (rank-1) * bars / count == slot { continue }
                    let x = (d.x - 10) * 8 * pose.scale
                    let y = (d.y - 10) * 8 * pose.scale
                    let originX = x * c - y * s
                    let originY = y * c + x * s
                    let u = (Double(slot) + 0.5) / Double(bars)
                    let target = (u - 0.5) * 240
                    let rise = min(1, max(0, (progress - 0.45 - 0.22 * abs(2*u - 1)) / 0.33))
                    let px = originX + (target - originX) * spread
                    let py = originY * (1 - flatten)
                    let width = d.r * 16 * pose.scale * (1-spread) + 4.5 * spread
                    let pulse = 0.22 + 0.78 * abs(sin(Double(slot)*0.83 + time*5))
                    let height = width + rise * rise * (3 - 2*rise) * 64 * sin(.pi*u) * pulse * (0.06 + volume)
                    let rect = CGRect(x: px-width/2, y: py-height/2, width: width, height: height)
                    let alpha = d.a * (1-spread) + spread
                    context.fill(Path(roundedRect: rect, cornerRadius: width/2), with: .color(Palette.green.opacity(alpha)))
                }
            }.frame(height: 194).shadow(color: Palette.green.opacity(0.33), radius: 5)
        }
        .onChange(of: recording, initial: true) { _, value in
            motion.change(value, at: Date.timeIntervalSinceReferenceDate)
        }
        .accessibilityHidden(true)
    }
}

/// Freeze the rotational phase at the start of the change, then spread
/// the dots in left-to-right order. A quick reversal starts from the same
/// positions. The audio session never waits for the animation.
struct SignalMotion {
    private var start = 0.0
    private var from = 0.0
    private var forward = false
    private var frozen = 0.0
    private var epoch = Date.timeIntervalSinceReferenceDate
    private(set) var slots = Array(PillSignal.dots.indices)

    func progress(_ t: Double) -> Double {
        let travel = max(0, t-start) / (forward ? 0.56 : 0.32)
        return forward ? min(1, from+travel) : max(0, from-travel)
    }

    func pose(_ t: Double) -> (angle: Double, scale: Double) {
        let age = t == 0 ? 0 : progress(t) > 0 ? frozen : max(0, t-epoch)
        let breath = (1 - cos(.pi * age / PillSignal.breathDuration)) / 2
        return (-2 * .pi * age / PillSignal.spinDuration,
                PillSignal.small + (PillSignal.large - PillSignal.small) * breath)
    }

    mutating func change(_ value: Bool, at t: Double) {
        guard value != forward else { return }
        let current = progress(t)
        if value && current == 0 {
            frozen = t-epoch
            let angle = pose(t).angle
            let xs = PillSignal.dots.map { $0.x * cos(angle) - $0.y * sin(angle) }
            let order = xs.indices.sorted { xs[$0] < xs[$1] }
            for (slot, index) in order.enumerated() { slots[index] = slot }
        }
        if !value { epoch = t + current * 0.32 - frozen }
        start = t
        from = current
        forward = value
    }
}
