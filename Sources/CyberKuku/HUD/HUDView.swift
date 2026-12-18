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

struct HUDView: View {
    let items: [OrbitTask]
    var demo = false
    var left = false
    var phase = OrbitPhase.open
    var canvas = HUDLayout.size
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    private var paper: Color { scheme == .dark ? Color(red: 0.09, green: 0.16, blue: 0.15) : Color(red: 1, green: 0.98, blue: 0.91) }
    private var ink: Color { scheme == .dark ? Color(red: 1, green: 0.98, blue: 0.91) : Color(red: 0.07, green: 0.19, blue: 0.16) }
    private let colors = [Color(red: 0.95, green: 0.39, blue: 0.2), Color(red: 0.15, green: 0.63, blue: 0.51),
                          Color(red: 0.94, green: 0.67, blue: 0.18), Color(red: 0.91, green: 0.42, blue: 0.53)]
    private var open: Bool { phase == .open }
    private var quiet: Bool { phase == .quiet }

    private func node(_ task: OrbitTask, index: Int) -> some View {
        let active = index == 0
        let slot = task.candidate ? 3 : index
        let angle = [-0.115,0.50,1.10,-1.02][slot]
        let tint = colors[task.id % colors.count]
        let width: CGFloat = open ? (active ? 348 : 254) : 204
        let diameter: CGFloat = quiet ? (active ? 10 : 6) : (active ? (open ? 44 : 19) : (open ? 21 : 12))
        let offset = diameter / 2 + (open ? (active ? 26 : 15) : 11) + width / 2
        return ZStack {
            Marble(id:task.id,diameter:diameter)
                .opacity(task.candidate ? 0.12 : 1)
                .shadow(radius: 2, y: 2)
                .overlay {
                    if active || task.candidate {
                        Circle().inset(by: open ? -8 : -4)
                            .stroke(tint, style: StrokeStyle(lineWidth: 1.6, dash: task.candidate ? [3,4] : []))
                    }
                }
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

    var body: some View {
        ZStack {
            if open {
                OrbitArt(active: colors[(items.first?.id ?? 0) % 4])
                    .scaleEffect(x: left ? -1 : 1, y: 1)
            }
            ForEach(items) { task in
                node(task, index: items.firstIndex(of: task) ?? 0)
            }
            if open, let image = CatCompanionView.catArtwork {
                Capsule().fill(ink.opacity(0.82)).frame(width:83,height:2).position(x:left ? 79 : 511,y:264)
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .frame(width: 62, height: 105).scaleEffect(x: left ? 1 : -1)
                    .position(x: left ? 79 : 511, y: 212)
                if items.first?.resumed == true {
                    Text(demo ? "财务回啦！" : "接着来？").font(.headline).padding(12)
                        .background(paper, in: Capsule()).foregroundStyle(ink)
                        .position(x: left ? 92 : 498, y: 114)
                }
            }
            if demo { Text("演示").font(.caption).foregroundStyle(ink).padding(5).background(paper, in: Capsule()).position(x: left ? 42 : 548, y: 511) }
        }
        .frame(width: HUDLayout.size.width, height: HUDLayout.size.height)
        .animation(reduced ? nil : .easeInOut(duration: 0.86), value: items)
        .animation(reduced ? nil : .easeInOut(duration: 0.655), value: phase)
        .scaleEffect(min(canvas.width / HUDLayout.size.width, canvas.height / HUDLayout.size.height))
        .frame(width: canvas.width, height: canvas.height)
        .allowsHitTesting(false)
    }
}
