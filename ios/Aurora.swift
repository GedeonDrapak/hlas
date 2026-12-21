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

/// Soft washes only. Keep the clock local to this layer so labels and
/// controls don't rerender while the gradient moves.
struct Aurora: View {
    let active: Bool
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var conserving = ProcessInfo.processInfo.isLowPowerModeEnabled
    #if DEBUG && targetEnvironment(simulator)
    private let design = UserDefaults.standard.integer(forKey: "HlasBackdrop")
    #else
    private let design = 1
    #endif

    var body: some View {
        let still = reduced || conserving || phase != .active
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: still)) { tick in
            let t = still ? 0 : tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 12) * .pi / 6
            Canvas { context, size in
                let w = size.width, h = size.height
                let jade = Color(red: 0.02, green: 0.63, blue: 0.36)
                let deep = Color(red: 0.02, green: 0.32, blue: 0.20)
                let mint = Palette.green
                let ink = Palette.ink
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(ink))
                func wash(_ color: Color, _ alpha: Double, _ x: Double, _ y: Double,
                          _ width: Double, _ height: Double, _ rotation: Double = 0) {
                    var g = context
                    g.translateBy(x: x*w, y: y*h)
                    g.rotate(by: .radians(rotation))
                    g.scaleBy(x: width*w, y: height*h)
                    let stops = Gradient(stops: [
                        .init(color: color.opacity(alpha), location: 0),
                        .init(color: color.opacity(alpha*0.81), location: 0.25),
                        .init(color: color.opacity(alpha*0.36), location: 0.56),
                        .init(color: color.opacity(alpha*0.075), location: 0.83),
                        .init(color: color.opacity(0), location: 1)
                    ])
                    g.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
                           with: .radialGradient(stops, center: .zero, startRadius: 0, endRadius: 1))
                }
                let x = sin(t), y = cos(t), z = sin(2*t + 1)
                switch design {
                #if DEBUG && targetEnvironment(simulator)
                case 2: // Light from below
                    wash(deep, 0.65, 0.55 + x*0.37, 1.04, 1.36, 0.51)
                    wash(jade, 0.58, 0.62 - x*0.46, 1.04 + y*0.06, 0.89, 0.3, x*0.31)
                    wash(mint, 0.44, 0.42 + y*0.44, 1.05 + z*0.04, 0.68, 0.22, -0.3*x)
                    wash(deep, 0.38, 0.27 - y*0.26, -0.06, 0.76, 0.29)
                case 3: // Eclipse
                    let cx = 0.50 + 0.38*x, cy = 1.27 + 0.055*y
                    wash(deep, 0.33, 0.5 - x*0.5, 0, 0.8, 0.37)
                    wash(jade, 0.62, cx, cy - 0.25, 1.28, 0.42)
                    wash(mint, 0.53, cx + 0.26*y, cy - 0.36, 0.89, 0.19)
                    let radius = h*0.5
                    let shade = Gradient(stops: [
                        .init(color: ink, location: 0.0),
                        .init(color: ink, location: 0.69),
                        .init(color: ink.opacity(0.94), location: 0.735),
                        .init(color: ink.opacity(0.30), location: 0.79),
                        .init(color: ink.opacity(0), location: 0.88)
                    ])
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .radialGradient(
                        shade, center: CGPoint(x: cx*w, y: cy*h), startRadius: 0, endRadius: radius))
                case 4: // Moving folds
                    wash(deep, 0.59, 0.5, 0.03, 1.32, 0.61)
                    for i in 0..<4 {
                        let u = Double(i)
                        let swing = sin(t + u*1.6)
                        wash(i == 2 ? mint : jade, 0.33 + 0.13*cos(t+u),
                             0.06 + u*0.32 + 0.15*swing, -0.02 + 0.06*cos(t+u),
                             0.24 + 0.06*cos(t+u), 0.52 + 0.12*swing, 0.39 + 0.34*swing)
                    }
                    wash(deep, 0.4, x*0.26, 0.92, 0.6, 0.42)
                #endif
                default: // Emerald mist
                    wash(deep, 0.75, 0.73 + 0.24*y, 0.04 + 0.08*x, 1.12, 0.5)
                    wash(jade, 0.51, 0.57 + 0.4*x, -0.045 + 0.08*y, 0.8, 0.30, 0.45*y)
                    wash(mint, 0.27, 0.71 + 0.28*z, -0.08 + 0.05*x, 0.5, 0.23)
                    wash(deep, 0.31, 0.16 - x*0.32, 1.05, 0.88, 0.31)
                }
            }
        }
        .overlay {
            EllipticalGradient(colors: [Palette.green.opacity(0.13), .clear], center: .center)
                .opacity(active ? 1 : 0).animation(reduced ? nil : .smooth(duration: 0.8), value: active)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            conserving = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .allowsHitTesting(false).accessibilityHidden(true)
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
