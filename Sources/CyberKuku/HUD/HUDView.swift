import SwiftUI

enum HUDLayout {
    static let size = CGSize(width: 590, height: 540)

    // Match the 1280 × 800 concept, including the active node at x ≈ 663.
    static func frame(in area: CGRect, left: Bool) -> CGRect {
        let scale = min(area.width / 1280, area.height / 800) / 0.84
        let width = (size.width * scale).rounded()
        let height = (size.height * scale).rounded()
        return CGRect(x: left ? area.minX : area.maxX - width,
                      y: (area.midY - height / 2 + 12 * scale).rounded(),
                      width: width, height: height)
    }
}

enum OrbitPhase { case open, edge, quiet }

struct CompanionPerch {
    let center: CGPoint
    let scale: CGFloat

    init(phase: OrbitPhase, left: Bool, speaking: Bool, task: Int = 0) {
        let point: CGPoint
        if speaking {
            point = CGPoint(x:457, y:438)
            scale = 1.22
        } else {
            switch phase {
            case .open:
                let rise: [CGFloat] = [0, 32, -26, 49]
                point = CGPoint(x:511,y:212-rise[task % 4])
                scale = 1.1
            case .edge: point = CGPoint(x:522,y:396); scale = 0.83
            case .quiet: point = CGPoint(x:551,y:361); scale = 0.72
            }
        }
        center = CGPoint(x: left ? HUDLayout.size.width-point.x : point.x, y: point.y)
    }

    func position(in frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX + center.x * frame.width / HUDLayout.size.width,
                y: frame.maxY - center.y * frame.height / HUDLayout.size.height)
    }
}

struct HUDView: View {
    let items: [OrbitTask]
    var demo = false
    var left = false
    var phase = OrbitPhase.open
    var canvas = HUDLayout.size
    var interruption: String?
    var perched = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    private var paper: Color { scheme == .dark ? Color(red: 0.09, green: 0.16, blue: 0.15) : Color(red: 1, green: 0.98, blue: 0.91) }
    private var ink: Color { scheme == .dark ? Color(red: 1, green: 0.98, blue: 0.91) : Color(red: 0.07, green: 0.19, blue: 0.16) }
    private let colors = [Color(red: 0.97, green: 0.54, blue: 0.5), Color(red: 0.3, green: 0.76, blue: 0.71),
                          Color(red: 0.98, green: 0.7, blue: 0.38), Color(red: 0.72, green: 0.55, blue: 0.9)]
    private var open: Bool { phase == .open }
    private var quiet: Bool { phase == .quiet }

    private func node(_ task: OrbitTask, index: Int) -> some View {
        let active = index == 0
        let slot = task.candidate ? 3 : index
        let angle = [-0.115,0.50,1.10,-1.02][slot]
        let tint = colors[task.id % colors.count]
        let width: CGFloat = open ? (active ? 331 : 254) : 204
        let diameter: CGFloat = quiet ? (active ? 10 : 6) : (active ? (open ? 61 : 22) : (open ? 30 : 15))
        let offset = diameter / 2 + (open ? (active ? 32 : 14) : 11) + width / 2
        return ZStack {
            Planet(id: task.id, diameter: diameter, active: active && open)
                .opacity(task.candidate ? 0.54 : 1)
                .shadow(color: tint.opacity(open ? 0.56 : 0.32), radius: open ? 9 : 2)
                .shadow(color: .indigo.opacity(0.2), radius: open ? 4 : 1, y: open ? 3 : 1)
            VStack(alignment: left ? .trailing : .leading, spacing: active && open ? 14 : 7) {
                Text(task.name + (task.candidate ? "？" : ""))
                    .font(.system(size: open ? (active ? 50 : 25) : (active ? 19 : 16), weight: active ? .heavy : .semibold))
                    .minimumScaleFactor(0.72)
                    .truncationMode(.middle)
                    .padding(.bottom, active && open ? 6 : 0)
                    .overlay(alignment: .bottom) {
                        if task.candidate && open {
                            Path { p in p.move(to:.zero); p.addQuadCurve(to:CGPoint(x:120,y:-1),control:CGPoint(x:62,y:4)) }.stroke(ink.opacity(0.6),style:StrokeStyle(lineWidth:1.2,dash:[3,5])).frame(width:120,height:1).offset(y:5)
                        } else if active && open { GeometryReader { box in
                            let w = box.size.width
                            Path { p in
                                p.move(to:.zero)
                                p.addQuadCurve(to:CGPoint(x:w,y:2),control:CGPoint(x:w*0.4,y:-5))
                                p.addQuadCurve(to:CGPoint(x:6,y:7),control:CGPoint(x:w*0.4,y:1))
                            }.fill(tint)
                        }.frame(height:6) }
                    }
                if open && !task.candidate && !task.note.isEmpty {
                    Text(task.note).font(.system(size: active ? 20 : 15, weight: .medium)).truncationMode(.middle)
                }
            }
            .lineLimit(1).foregroundStyle(ink)
            .shadow(color: paper, radius: 1).shadow(color: paper, radius: 3)
            .background {
                EllipticalGradient(colors: [paper.opacity(open ? 0.76 : 0.45),paper.opacity(0.38),paper.opacity(0)],endRadiusFraction:0.5)
                    .padding(.horizontal,open ? -74 : -32).padding(.vertical,open ? -52 : -22)
            }
            .frame(width: width, alignment: left ? .trailing : .leading)

            .opacity(quiet ? 0 : task.candidate ? 0.78 : 1)
            .offset(x: left ? -offset : offset)
        }
        .modifier(OrbitPosition(angle:angle,fold:open ? 0 : 1,rest:quiet ? 1 : 0,left:left))
    }

    private var orbit: some View {
        ZStack {
            if open {
                OrbitArt(active: colors[(items.first?.id ?? 0) % 4], moving: interruption == nil)
                    .scaleEffect(x: left ? -1 : 1, y: 1)
            }
            ForEach(items) { task in
                node(task, index: items.firstIndex(of: task) ?? 0)
            }
            if open && perched && interruption == nil {
                let perch = CompanionPerch(phase: phase, left: left, speaking: false, task: items.first?.id ?? 0)
                Capsule().fill(LinearGradient(colors:[.clear,ink.opacity(0.78),.clear],
                                               startPoint:.leading,endPoint:.trailing))
                    .frame(width: 101,height: 2).position(x: perch.center.x, y: perch.center.y + 52)
            }
        }
        .blur(radius: interruption == nil ? 0 : 4.5)
        .opacity(interruption == nil ? 1 : 0.46)
    }

    var body: some View {
        let scale = min(canvas.width / HUDLayout.size.width, canvas.height / HUDLayout.size.height)
        ZStack {
            orbit.frame(width: HUDLayout.size.width, height: HUDLayout.size.height)
                .scaleEffect(scale)
            // Lay out lettering and ink directly at the final point size. Never
            // upscale the comic as part of the defocused orbital canvas.
            if let interruption {
                Interjection(message: interruption, context: items.first?.name ?? "", left: left, scale: scale)
                    .transition(reduced ? .opacity : .scale(scale: 0.13, anchor: UnitPoint(x: left ? 0.22 : 0.78, y: 0.76)).combined(with: .opacity))
            }
            if demo {
                Text("演示").font(.system(size: 10*scale)).foregroundStyle(ink)
                    .padding(5*scale).background(paper, in: Capsule())
                    .position(x: (left ? 42 : 548)*scale, y: 511*scale)
            }
        }
        .frame(width: canvas.width, height: canvas.height)
        .animation(reduced ? nil : .easeInOut(duration: 0.86), value: items)
        .animation(reduced ? nil : .easeInOut(duration: 0.655), value: phase)
        .animation(reduced ? nil : (interruption == nil ? .easeOut(duration: 0.24) :
                       .spring(response: 0.38, dampingFraction: 0.71).delay(0.13)), value: interruption)
        .allowsHitTesting(false)
    }
}
