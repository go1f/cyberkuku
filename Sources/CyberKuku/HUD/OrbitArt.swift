import SwiftUI

/// Same projected ellipse as the node choreography and the baked dust lane.
enum OrbitPath {
    static func point(_ angle: Double, spread: Double = 0) -> CGPoint {
        CGPoint(x: 464.2 - (394.8 + spread) * cos(angle),
                y: 270 + (238 + spread * 0.6) * sin(angle))
    }

    static func stroke(from a: Double, to b: Double, spread: Double = 0) -> Path {
        let n = max(3, Int(abs(b - a) * 65))
        var line = Path()
        line.move(to: point(a, spread: spread))
        for index in 1...n {
            line.addLine(to: point(a + (b-a) * Double(index)/Double(n), spread: spread))
        }
        return line
    }
}

struct OrbitArt: View {
    let active: Color
    var moving = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    private static let nebula = Bundle.main.url(forResource: "Nebula", withExtension: "png", subdirectory: "Planets")
        .flatMap { NSImage(contentsOf: $0) }?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    private let pearl = Color(red: 1, green: 0.95, blue: 0.79)
    private let sea = Color(red: 0.13, green: 0.32, blue: 0.38)
    private var day: Bool { scheme == .light }

    var body: some View {
        ZStack {
            if let image = Self.nebula {
                Image(decorative: image, scale: 3)
                    .resizable().interpolation(.high).opacity(day ? 0.88 : 0.94)
            }
            Canvas { ctx, _ in
                let sheen = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [pearl.opacity(0.12), day ? sea.opacity(0.56) : pearl,
                                      pearl, active, pearl, day ? sea.opacity(0.54) : pearl, pearl.opacity(0.25)]),
                    startPoint: CGPoint(x: 0, y: 23), endPoint: CGPoint(x: 0, y: 512))
                // A fine illuminated spine, two broken, tilted arcs and a falloff around the sunward side.
                let spine = OrbitPath.stroke(from: -1.92, to: 1.92)
                ctx.stroke(spine, with: .color(sea.opacity(0.25)), lineWidth: 1.9)
                ctx.stroke(spine, with: sheen, lineWidth: 1.05)
                for (a, b, spread) in [(-1.78, 0.44, 15.0), (-0.8, 1.92, -11.0), (0.3, 1.31, 28.0)] {
                    let thread = OrbitPath.stroke(from: a, to: b, spread: spread)
                    ctx.stroke(thread, with: .linearGradient(
                        Gradient(colors: [.clear, pearl.opacity(0.94), .clear]),
                        startPoint: OrbitPath.point(a), endPoint: OrbitPath.point(b)), lineWidth: 0.75)
                }
                let flare = OrbitPath.point(-0.115)
                ctx.fill(Path(ellipseIn: CGRect(x: flare.x-70, y: flare.y-70, width: 140, height: 140)),
                         with: .radialGradient(Gradient(colors: [active.opacity(0.67), active.opacity(0)]),
                                               center: flare, startRadius: 15, endRadius: 70))
            }
            if moving && !reduced {
                TimelineView(.animation(minimumInterval: 1/24.0)) { tick in
                    let t = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 120)
                    Canvas { context, _ in
                        Self.glints(&context, time: t)
                    }
                }
            }
        }
        .mask(LinearGradient(colors: [.black, .clear], startPoint: UnitPoint(x: 0.84, y: 0.5), endPoint: .trailing))
        .accessibilityHidden(true)
    }

    private static func glints(_ ctx: inout GraphicsContext, time: Double) {
        let light = Color(red: 1, green: 0.97, blue: 0.85)
        // Trails follow orbital phase, so each head and its taper move together.
        for i in 0..<3 {
            let cycle = [12.0, 20.0, 15.0][i]
            let angle = (time/cycle + Double(i)*0.37).truncatingRemainder(dividingBy: 1) * 4.4 - 2.1
            let spread = [0.0, 15, -11][i]
            let head = OrbitPath.point(angle, spread: spread)
            let tail = OrbitPath.point(angle-0.32, spread: spread)
            let trail = OrbitPath.stroke(from: angle-0.32, to: angle, spread: spread)
            ctx.stroke(trail, with: .linearGradient(Gradient(colors: [.clear, light]), startPoint: tail, endPoint: head), lineWidth: 1.65)
            let glow = CGRect(x: head.x-14, y: head.y-14, width: 28, height: 28)
            ctx.fill(Path(ellipseIn: glow), with: .radialGradient(Gradient(colors: [light, light.opacity(0.24), .clear]), center: head, startRadius: 0, endRadius: 14))
            ctx.fill(Path(ellipseIn: glow.insetBy(dx: 12, dy: 12)), with: .color(.white))
        }
        for i in 1...72 {
            let n = Double(i)
            let angle = (n * 0.618034 + time / 60).truncatingRemainder(dividingBy: 1) * 4 - 2
            let p = OrbitPath.point(angle, spread: sin(n*42.2) * (16 + 53*cos(n*5.1)))
            let shine = pow(0.5 + 0.5 * sin(time * .pi * 0.5 + n), 3)
            let rad = 0.45 + shine * 0.85
            ctx.fill(Path(ellipseIn: CGRect(x: p.x-rad, y: p.y-rad, width: 2*rad, height: 2*rad)),
                     with: .color(light.opacity(0.28+shine*0.72)))
            if i.isMultiple(of: 5) {
                var star = Path()
                star.move(to: CGPoint(x:p.x, y:p.y - shine*8))
                for (x,y) in [(6,0),(0,8),(-6,0),(0,-8)] {
                    star.addQuadCurve(to: CGPoint(x:p.x + Double(x)*shine, y:p.y + Double(y)*shine), control:p)
                }
                ctx.fill(star, with: .color(light.opacity(shine)))
            }
        }
    }
}

// Interpolate the angle, rather than taking a chord through the working area.
struct OrbitPosition: AnimatableModifier {
    var angle: Double
    var fold: Double
    var rest: Double
    let left: Bool
    var animatableData: AnimatablePair<Double,AnimatablePair<Double,Double>> {
        get { .init(angle,.init(fold,rest)) }
        set { angle = newValue.first; fold = newValue.second.first; rest = newValue.second.second }
    }
    func body(content: Content) -> some View {
        let row = (angle+1.04)*1.5
        let edgeX = 331 + 22*pow(row-1.5,2)/2.25
        let point = OrbitPath.point(angle)
        let x = point.x*(1-fold) + edgeX*(fold-rest) + 576*rest
        let y = point.y*(1-fold) + (172+row*64)*(fold-rest) + (240+row*19)*rest
        content.position(x:left ? 590-x : x,y:y)
    }
}
