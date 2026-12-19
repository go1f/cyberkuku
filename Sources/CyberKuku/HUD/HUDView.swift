import SwiftUI

enum HUDLayout {
    static let size = CGSize(width: 280, height: 480)

    static func frame(in area: CGRect, left: Bool) -> CGRect {
        let scale = min(area.width / 1120, area.height / 630)
        let width = (size.width * scale).rounded()
        let height = (size.height * scale).rounded()
        return CGRect(x: left ? area.minX : area.maxX - width,
                      y: (area.midY - height / 2).rounded(),
                      width: width, height: height)
    }
}

enum OrbitPhase { case open, edge, quiet }

struct CompanionPerch {
    let center: CGPoint
    let scale: CGFloat

    init(phase: OrbitPhase, left: Bool, speaking: Bool, task: Int = 0) {
        let point = speaking ? CGPoint(x:217,y:320) : CGPoint(x:207,y:82)
        scale = speaking ? 0.78 : 1.08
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
    static func lines(_ name: String) -> [String] {
        if name.count <= 3 || (name.count <= 10 && name.allSatisfy({ $0.isASCII && !$0.isWhitespace })) {
            return [name,""]
        }
        let first = name.prefix(while: { $0.isASCII && !$0.isWhitespace })
        let n = first.isEmpty ? 2 : min(first.count,name.count/2 + 1)
        return [String(name.prefix(n)),String(name.dropFirst(n)).trimmingCharacters(in:.whitespaces)]
    }

    var body: some View {
        let s = canvas.height/480
        let dark = scheme == .dark
        let ink = dark ? Color(red:1,green:0.97,blue:0.89) : Color(red:0.08,green:0.15,blue:0.24)
        let accent = dark ? Color(red:1,green:0.73,blue:0.49) : Color(red:0.61,green:0.19,blue:0.11)
        ZStack(alignment:.topLeading) {
            Color.clear
            if let interruption {
                Interjection(message: interruption, context: items.first?.name ?? "", left:left, scale:canvas.width/590)
                    .position(x:canvas.width/2,y:240*s)
            } else if let task = items.first, phase != .quiet {
                let words = Self.lines(task.name)
                Text("正在做").font(.system(size:18*s,weight:.semibold)).foregroundStyle(accent)
                    .offset(x:(left ? 119 : 19)*s,y:42*s)
                Canvas { c,_ in
                    c.scaleBy(x:s,y:s)
                    if left { c.translateBy(x:280,y:0); c.scaleBy(x:-1,y:1) }
                    var p = Path()
                    p.move(to:CGPoint(x:14,y:144))
                    p.addQuadCurve(to:CGPoint(x:246,y:129),control:CGPoint(x:116,y:135))
                    p.addLine(to:CGPoint(x:243,y:131))
                    p.addQuadCurve(to:CGPoint(x:10,y:149),control:CGPoint(x:137,y:142))
                    p.closeSubpath()
                    c.fill(p,with:.color(accent))
                }
                VStack(alignment:.leading,spacing:8*s) {
                    Text(verbatim:words[0]).frame(width:143*s,height:77*s,alignment:.leading)
                        .padding(.leading, left ? 100*s : 0)
                    Text(verbatim:words[1]).frame(width:248*s,height:80*s,alignment:.leading)
                }
                .font(HUDTypography.display(67*s))
                .rotationEffect(.degrees(left ? 3.6 : -3.6), anchor:left ? .trailing : .leading)
                .minimumScaleFactor(0.46).offset(x:15*s,y:61*s)
                .id(task.id)
                .transition(reduced ? .opacity : .asymmetric(insertion:.offset(y:115*s).combined(with:.opacity),removal:.opacity))
                Text(verbatim:task.note).font(.system(size:19*s,weight:.medium))
                    .frame(width:245*s,alignment:.leading).offset(x:18*s,y:242*s)
                if let other = items.last, items.count == 2 {
                    VStack(alignment:.leading,spacing:6*s) {
                        HStack(spacing:10*s) {
                            if other.canReturn {
                                Label("切回",systemImage:"arrow.uturn.backward").fontWeight(.bold)
                                    .foregroundStyle(dark ? Color.black : Color.white)
                                    .frame(width:93*s,height:32*s)
                                    .background(accent).rotationEffect(.degrees(-2))
                            } else { Text(other.candidate ? "新任务？" : "刚才") }
                            Text(verbatim:other.note)
                        }.font(.system(size:17*s,weight:.medium)).frame(height:32*s)
                        Text(verbatim:other.name).font(HUDTypography.display((other.candidate ? 31 : 37)*s))
                            .minimumScaleFactor(0.62)
                    }.frame(width:245*s,alignment:.leading).offset(x:16*s,y:297*s)
                    .id(other.id).transition(.opacity)
                }
            }
            if demo { Text("演示").font(.system(size:11*s)).opacity(0.72).offset(x:18*s,y:422*s) }
        }
        .frame(width:canvas.width,height:canvas.height)
        .lineLimit(1).minimumScaleFactor(0.8).truncationMode(.middle)
        .foregroundStyle(ink)
        .shadow(color:(dark ? Color.black : Color.white).opacity(0.8),radius:1)
        .animation(reduced ? nil : .easeInOut(duration:0.52),value:items.first?.id)
        .animation(reduced ? nil : .easeOut(duration:0.22),value:interruption)
        .allowsHitTesting(false)
    }
}
