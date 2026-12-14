import SwiftUI

struct Aurora: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.scenePhase) private var scene
    @State private var index = 0
    @State private var glowing = false
    private let colors: [Color] = [
        Color(red: 0.13, green: 0.28, blue: 0.69),
        Color(red: 0.05, green: 0.48, blue: 0.58),
        Color(red: 0.08, green: 0.56, blue: 0.27),
        Color(red: 0.53, green: 0.6, blue: 0.10),
        Color(red: 0.73, green: 0.42, blue: 0.12),
        Color(red: 0.38, green: 0.29, blue: 0.66)
    ]
    var body: some View {
        ZStack {
            Color(white: 0.06)
            ZStack {
                LinearGradient(colors: [.clear, Color(red: 0.07, green: 0.13, blue: 0.32)],
                               startPoint: .center, endPoint: .bottom)
                EllipticalGradient(colors: [Color.indigo.opacity(0.33), Color.blue.opacity(0.12), .clear],
                                   center: UnitPoint(x: 0.16, y: 1.02), endRadiusFraction: 0.38)
                EllipticalGradient(colors: [Color.blue.opacity(0.22), .clear],
                                   center: UnitPoint(x: 0.98, y: 0.86), endRadiusFraction: 0.34)
            }.opacity(glowing ? 0.18 : 1)
            if glowing {
                ZStack {
                    LinearGradient(colors: [colors[index], colors[(index + colors.count - 1) % colors.count]],
                                   startPoint: .leading, endPoint: .trailing)
                    EllipticalGradient(colors: [colors[(index + 1) % colors.count].opacity(0.78), .clear],
                        center: UnitPoint(x: index.isMultiple(of: 2) ? 0.05 : 0.82, y: 0.06), endRadiusFraction: 0.64)
                }
                .mask(LinearGradient(stops: [
                    .init(color: Color(white: 0.94), location: 0),
                    .init(color: Color(white: 0.94).opacity(0.36), location: 0.2),
                    .init(color: Color(white: 0.94).opacity(0.1), location: 0.44),
                    .init(color: .clear, location: 0.68)
                ], startPoint: .top, endPoint: .bottom))
                .transition(.opacity)
            }
        }
        .task(id: active && scene == .active) {
            guard active && scene == .active else {
                withAnimation(reduced ? nil : .easeOut(duration: 0.7)) { glowing = false }
                return
            }
            index = 0
            withAnimation(reduced ? nil : .smooth(duration: 0.48)) { glowing = true }
            guard !reduced else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(1220)) } catch { return }
                withAnimation(.easeInOut(duration: 1.35)) { index = (index + 1) % colors.count }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Keep animated drawing confined to the microphone control. Each lobe
/// follows the input level, with a soft blue base and a narrow ice highlight.
struct VoiceGlass: View {
    let active: Bool
    let level: () -> Float
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        ZStack {
            Capsule().fill(.ultraThinMaterial)
            Capsule().fill(Color(red: 0.14, green: 0.22, blue: 0.48).opacity(active ? 0.2 : 0.46))
            if active {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduced || phase != .active)) { time in
                    let t = reduced ? 0 : time.date.timeIntervalSinceReferenceDate
                    let amplitude = reduced ? 0.4 : Double(level())
                    Canvas { ctx, size in
                        ctx.addFilter(.blur(radius: 6))
                        for band in 0..<3 {
                            let colors = [Color(red: 0.16, green: 0.39, blue: 0.94),
                                          Color(red: 0.28, green: 0.66, blue: 0.98),
                                          Color(red: 0.80, green: 0.96, blue: 0.98)]
                            let base = [0.39, 0.19, 0.07][band]
                            var p = Path()
                            p.move(to: CGPoint(x: -16, y: size.height + 16))
                            for i in -3...63 {
                                let u = Double(i) / 60
                                let a = 0.5 + 0.5 * sin(u * 11 + t * 3.5 + Double(band))
                                let b = 0.5 + 0.5 * cos(u * 17 - t * 2.3)
                                let rise = (0.03 + amplitude * 0.28) * a + b * 0.09
                                p.addLine(to: CGPoint(x: size.width * u, y: size.height * (1 - base - rise)))
                            }
                            p.addLine(to: CGPoint(x: size.width + 16, y: size.height + 16))
                            p.closeSubpath()
                            ctx.fill(p, with: .color(colors[band]))
                        }
                    }
                }
                .transition(.opacity)
            }
        }
        .clipShape(Capsule())
        .overlay(Capsule().stroke(Color(white: 0.91).opacity(0.16)))
        .shadow(color: Color.blue.opacity(active ? 0.48 : 0.16), radius: 19)
        .animation(reduced ? nil : .smooth(duration: 0.38), value: active)
        .accessibilityHidden(true)
    }
}
