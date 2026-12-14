import SwiftUI
import ThinkingOrbsKit

/// Static contours sit behind the live signal. Only the small sphere needs
/// a clock, and it stops when the app is inactive or motion is reduced.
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
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Palette.green.opacity(0.23), .clear], center: .center, startRadius: 0, endRadius: 96))
            Circle().stroke(Palette.green.opacity(0.32), style: StrokeStyle(lineWidth: 4, dash: [0.8, 5]))
                .padding(9)
            Circle().stroke(Palette.green.opacity(0.17), lineWidth: 0.7).padding(24)
            TimelineView(.animation(minimumInterval: 1/30, paused: reduced || phase != .active)) { clock in
                let time = reduced ? 0 : clock.date.timeIntervalSinceReferenceDate
                Canvas { ctx, size in
                    let preset = resolvePreset(.searching, .px64)
                    let frame = orbFrame(preset, size: 64, t: time * preset.speed * 0.48)
                    ctx.scaleBy(x: size.width/64, y: size.height/64)
                    for d in frame.dots {
                        let color = Palette.green.opacity(min(1, max(0.2, d.a * (1.7 - d.white * 0.5))))
                        ctx.fill(Path(ellipseIn: CGRect(x:d.x-d.r,y:d.y-d.r,width:2*d.r,height:2*d.r)), with:.color(color))
                    }
                }
            }.padding(17).shadow(color: Palette.green.opacity(0.46), radius: 6)
            ForEach([0,1,2,3], id: \.self) { i in
                Image(systemName: "plus").font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.green.opacity(0.76))
                    .offset(x: i.isMultiple(of: 2) ? -100 : 100, y: i < 2 ? -74 : 74)
            }
        }.frame(width: 194,height: 194).accessibilityHidden(true)
    }
}
