import SwiftUI
import ThinkingOrbsKit
import HlasCore

struct SoftFocus: ViewModifier {
    var amount: CGFloat
    func body(content: Content) -> some View {
        content.blur(radius: 9 * amount).scaleEffect(1 - amount * 0.045)
            .offset(y: amount * 10).opacity(1 - amount)
    }
}

extension AnyTransition {
    static var focus: AnyTransition {
        .modifier(active: SoftFocus(amount: 1), identity: SoftFocus(amount: 0))
    }
}

struct Frost: ViewModifier {
    var radius: CGFloat
    func body(content: Content) -> some View {
        let surface = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background {
            surface.fill(.ultraThinMaterial)
                .overlay(surface.fill(LinearGradient(colors: [
                    Color(white: 0.075).opacity(0.35), Color(white: 0.055).opacity(0.7),
                    Palette.green.opacity(0.11)], startPoint: .bottomLeading, endPoint: .topTrailing)))
        }
            .overlay(surface.stroke(LinearGradient(colors: [Color(white: 0.9).opacity(0.24),
                .clear, Palette.green.opacity(0.18)], startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: 0.8).allowsHitTesting(false))
    }
}

/// Render broad out-of-focus light once, moving the layer only on transitions.
struct Aurora: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                Color(white: 0.063)
                EllipticalGradient(colors: [Color(red: 0.05, green: 0.41, blue: 0.24), .clear],
                    center: UnitPoint(x: active ? 0.23 : 0.86, y: active ? 0.33 : 0.03), endRadiusFraction: 0.62)
                Canvas { context, size in
                    let w = size.width, h = size.height
                    var edge = Path()
                    edge.move(to: CGPoint(x: -0.15*w, y: 0.50*h))
                    edge.addCurve(to: CGPoint(x: 1.15*w, y: 0.04*h),
                        control1: CGPoint(x: 0.78*w, y: 0.38*h),
                        control2: CGPoint(x: 0.44*w, y: -0.1*h))
                    for (width, blur, opacity) in [(0.23,0.15,0.32),(0.07,0.06,0.48),(0.01,0.018,0.74)] {
                        context.drawLayer { layer in
                            layer.addFilter(.blur(radius: w * blur))
                            layer.stroke(edge, with: .linearGradient(Gradient(colors: [.clear, Palette.green.opacity(opacity),
                                Color(red: 0.58, green: 0.99, blue: 0.74).opacity(opacity), .clear]),
                                startPoint: .zero, endPoint: CGPoint(x:w,y:0)), lineWidth: w * width)
                        }
                    }
                }
                .frame(width: w, height: h)
                .mask(LinearGradient(colors: [.clear, Color(white: 0.97)], startPoint: .top, endPoint: UnitPoint(x:0.5,y:0.12)))
                .offset(x: active ? -0.09*w : 0, y: active ? 0.10*h : -0.08*h)
                .opacity(active ? 0.42 : 0.78)
                LinearGradient(colors: [.clear, Color(white: 0.063).opacity(0.96)],
                               startPoint: .top, endPoint: UnitPoint(x:0.5,y:0.59))
                EllipticalGradient(colors: [Palette.green.opacity(active ? 0.15 : 0.065), .clear],
                                   center: UnitPoint(x:0.2,y:1.04), endRadiusFraction: 0.40)
            }.clipped().animation(reduced ? nil : .smooth(duration: 0.85), value: active)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Smooth the audio envelope locally so irregular microphone callbacks
/// never invalidate the rest of the screen.
private final class Envelope {
    var value = 0.0
    var last = 0.0
    func sample(_ input: Double, at time: Double) -> Double {
        let dt = min(0.1, max(0, time-last))
        last = time
        value += (input-value) * (1-exp(-dt / (input > value ? 0.065 : 0.21)))
        return value
    }
}

struct Ribbon {
    let time: Double
    let level: Double
    let spread: Double
    func height(_ u: Double, layer: Double) -> Double {
        let weight = pow(max(0, sin(.pi*u)), 1.7)
        let phase = u * 10.4 - time * 2.8 + layer * 1.24
        let bend = sin(u * 5.7 + time * 1.5 + layer * 0.7)
        return weight * spread * (5 + level * 55) * (sin(phase) * 0.76 + bend * 0.44 + layer * 0.22)
    }

    func draw(_ ctx: inout GraphicsContext) {
        let ice = Color(red: 0.82, green: 0.99, blue: 0.88)
        let mint = Palette.green
        let light = Gradient(colors: [.clear, mint, ice, mint, .clear])
        let ink = GraphicsContext.Shading.linearGradient(light, startPoint: CGPoint(x:-165,y:0), endPoint: CGPoint(x:165,y:0))
        var spine = Path()
        for i in -8...8 {
            let layer = Double(i)/8
            var path = Path()
            for j in 0...96 {
                let u = Double(j)/96
                let p = CGPoint(x: (u-0.5)*324, y: height(u,layer:layer))
                if j == 0 { path.move(to:p) } else { path.addLine(to:p) }
            }
            if i == 0 { spine = path }
            var strand = ctx
            strand.opacity = i.isMultiple(of: 4) ? 0.58 : 0.18
            strand.stroke(path, with: ink, lineWidth: i.isMultiple(of: 4) ? 0.95 : 0.55)
        }
        for (blur,width) in [(17.0,18.0),(5.0,6.0)] {
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: blur))
                layer.opacity = 0.62
                layer.stroke(spine, with: ink, lineWidth: width)
            }
        }
        ctx.stroke(spine, with: ink, lineWidth: 1.8)
    }
}

struct SignalGlobe: View {
    let recording: Bool
    let level: () -> Float
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var motion = SignalMotion()
    @State private var envelope = Envelope()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: phase != .active || (reduced && !recording))) { clock in
            let time = clock.date.timeIntervalSinceReferenceDate
            let progress = reduced ? (recording ? 1.0 : 0.0) : motion.progress(time)
            let pose = motion.pose(reduced ? 0 : time)
            let volume = envelope.sample(recording ? Double(level()) : 0, at: time)
            let ribbon = Ribbon(time: reduced ? 0 : time, level: volume, spread: progress * progress)
            Canvas { context, size in
                let scale = min(1.0, size.width / 358)
                context.translateBy(x: size.width/2, y: size.height/2)
                context.scaleBy(x: scale, y: scale)
                let halo = CGRect(x: -112, y: -112, width: 224, height: 224)
                context.fill(Path(ellipseIn: halo), with: .radialGradient(Gradient(colors: [
                    Palette.green.opacity(0.13), .clear]), center: .zero,startRadius: 0,endRadius: 108))
                let blend = min(1, max(0, (progress - 0.4) / 0.53))
                if blend > 0 {
                    var layer = context
                    layer.opacity = blend
                    ribbon.draw(&layer)
                }
                guard blend < 1 else { return }
                let spread = progress * progress * (3 - 2 * progress)
                let c = cos(pose.angle), s = sin(pose.angle)
                for (i,d) in PillSignal.dots.enumerated() {
                    let x = (d.x - 10) * 8 * pose.scale
                    let y = (d.y - 10) * 8 * pose.scale
                    let u = (Double(motion.slots[i]) + 0.5) / Double(PillSignal.dots.count)
                    let px = (x*c-y*s)*(1-spread) + (u-0.5)*324*spread
                    let py = (y*c+x*s)*pow(1-progress, 3) + ribbon.height(u,layer:0)
                    let r = d.r * 8 * pose.scale * (1-spread) + spread
                    let rect = CGRect(x:px-r,y:py-r,width:2*r,height:2*r)
                    context.fill(Path(ellipseIn: rect), with: .color(Palette.green.opacity(d.a*(1-blend))))
                }
            }.frame(height: 194).shadow(color: Palette.green.opacity(0.34),radius: 6)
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

struct WeeklyPulse: View {
    @ObservedObject private var stats = SpeechStats.shared
    @AppStorage("disableLocalStats") private var disabled = false
    let open: () -> Void

    var body: some View {
        let week = stats.week
        let words = week.reduce(0) { $0 + $1.words }
        let peak = max(1, week.map(\.words).max() ?? 1)
        if words > 0 && !disabled {
            Button(action: open) {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Slova za 7 dní").font(.caption).foregroundStyle(Palette.secondary)
                        Text(words.formatted(.number.locale(Locale(identifier:"cs_CZ"))))
                            .font(.custom("Satoshi-Regular", size: 29, relativeTo: .title))
                            .contentTransition(.numericText())
                    }
                    Spacer()
                    HStack(alignment: .bottom, spacing: 7) {
                        ForEach(week, id: \.date) { day in
                            let ratio = CGFloat(day.words)/CGFloat(peak)
                            Capsule().fill(LinearGradient(colors: [Palette.green, Palette.green.opacity(0.16)],
                                startPoint: .bottom, endPoint: .top))
                                .frame(width: 6, height: 4 + ratio * 34)
                                .opacity(day.words == 0 ? 0.25 : 1)
                        }
                    }
                    Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(Palette.secondary)
                }.padding(.horizontal, 20).padding(.vertical, 12).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}
