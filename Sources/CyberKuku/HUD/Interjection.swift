import SwiftUI

/// One emphatic beat, followed by the host's normal persistent speech.
struct Interjection: View {
    let message: String
    let context: String
    let left: Bool
    let scale: CGFloat
    private let pen = Color(red: 0.15, green: 0.12, blue: 0.14)
    private let coral = Color(red: 1, green: 0.47, blue: 0.35)
    private let cream = Color(red: 1, green: 0.99, blue: 0.95)
    private let gold = Color(red: 1, green: 0.87, blue: 0.37)

    static func lines(_ message: String) -> [String] {
        let parts = message.split(whereSeparator: { "，。,！!\n".contains($0) }).map(String.init)
        if parts.count == 2 { return parts }
        guard message.count > 3 else { return [message] }
        let split = (message.count + 1) / 2
        return [String(message.prefix(split)), String(message.dropFirst(split))]
    }

    // Control points in the 1200 × 740 storyboard's coordinates.
    private static let cloud: Path = {
        var shape = Path()
        shape.move(to: .init(x: 606, y: 359))
        func curve(_ a: CGFloat,_ b: CGFloat,_ c: CGFloat,_ d: CGFloat,_ x: CGFloat,_ y: CGFloat) {
            shape.addCurve(to: .init(x: x, y: y), control1: .init(x: a, y: b), control2: .init(x: c, y: d))
        }
        curve(517,303,600,214,701,222)
        curve(715,165,829,148,889,196)
        curve(953,145,1083,199,1065,254)
        curve(1164,272,1165,380,1084,408)
        shape.addQuadCurve(to: .init(x:1044,y:470), control: .init(x:1088,y:441))
        shape.addLine(to: .init(x:1060,y:513))
        shape.addLine(to: .init(x:1006,y:482))
        curve(937,546,827,507,809,483)
        curve(733,534,563,474,606,359)
        shape.closeSubpath()
        return shape
    }()

    private var panel: some View {
        Canvas { c, _ in
            c.scaleBy(x: 0.75*scale, y: 0.75*scale)
            c.translateBy(x: -450, y: -30)
            var dots = Path()
            for j in -17...17 {
                for i in -23...23 {
                    let x = Double(i)*10 + (j.isMultiple(of: 2) ? 5 : 0), y = Double(j)*10
                    guard hypot(x/226,y/170) < 1 else { continue }
                    dots.addEllipse(in: CGRect(x:764+x,y:370+y,width:5,height:5))
                }
            }
            c.fill(dots, with:.color(coral))
            let rays: [(Int,Int,Int,Int)] = [(583,214,549,178),(609,199,596,161),(570,242,528,228),
                (1100,191,1139,143),(1127,212,1166,195),(610,510,539,569),(646,532,627,571),
                (576,496,491,526),(968,552,953,525),(981,552,983,530),(959,569,927,559)]
            var marks = Path()
            for (x,y,u,v) in rays {
                marks.move(to:.init(x:x,y:y))
                marks.addLine(to:.init(x:u,y:v))
            }
            let outline = StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round)
            c.stroke(marks, with:.color(pen), style:outline)
            var crown = Path()
            crown.move(to:.init(x:720,y:148))
            for (x,y) in [(755,98),(766,131),(809,84),(807,127),(856,103),(839,154)] {
                crown.addLine(to:.init(x:x,y:y))
            }
            crown.closeSubpath()
            c.fill(crown,with:.color(gold))
            c.stroke(crown,with:.color(pen),style:outline)
            let back = Self.cloud.offsetBy(dx:-10,dy:11)
            c.fill(back,with:.color(coral))
            c.stroke(back,with:.color(pen),style:outline)
            c.fill(Self.cloud,with:.color(cream))
            c.stroke(Self.cloud,with:.color(pen),style:outline)
        }
        .scaleEffect(x: left ? -1 : 1, y: 1)
    }

    var body: some View {
        let lines = Self.lines(message)
        ZStack {
            EllipticalGradient(colors: [cream, coral.opacity(0.29), coral.opacity(0)], endRadiusFraction: 0.5)
            panel
            VStack(spacing: 3*scale) {
                ForEach(lines.indices, id: \.self) { index in
                    let main = index == 0
                    let size: CGFloat = (main ? 91 : 72) * scale
                    Text(verbatim: lines[index] + (index == lines.count-1 && !lines[index].hasSuffix("！") ? "！" : ""))
                        .font(CompanionLettering.comicFontRegistered ?
                              .custom("ZCOOLKuaiLe-Regular", size: size) : .system(size: size, weight: .heavy))
                        .foregroundStyle(main ? pen : Color(red: 0.82, green: 0.22, blue: 0.11))
                        .lineLimit(1).minimumScaleFactor(0.25)
                        .background(alignment: .bottom) {
                            if !main {
                                GeometryReader { box in
                                    let w = box.size.width
                                    Path { p in
                                        p.move(to: .init(x: 0,y: 4))
                                        p.addQuadCurve(to: .init(x: w,y: 6), control: .init(x: w*0.5,y: -3))
                                        p.addLine(to: .init(x: w*0.94,y: 18))
                                        p.addLine(to: .init(x: w,y: 26))
                                        p.addLine(to: .init(x: 0,y: 28))
                                    }.fill(gold).scaleEffect(x: 1, y: scale, anchor: .bottom)
                                }.frame(height: 28).padding(.horizontal,-7*scale)
                            }
                        }
                        .offset(x: (main ? -16 : 21)*scale)
                }
            }
            .frame(width: 300*scale)
            .rotationEffect(.degrees(left ? 5 : -5))
            .position(x: (left ? 284 : 306)*scale, y: 233*scale)
            if !context.isEmpty {
                Text(verbatim: context).font(.system(size:16*scale,weight:.semibold)).lineLimit(1)
                    .truncationMode(.middle).foregroundStyle(cream)
                    .padding(.horizontal,14*scale).padding(.vertical,7*scale).background(pen)
                    .frame(maxWidth:224*scale)
                    .rotationEffect(.degrees(left ? -4 : 4))
                    .position(x:(left ? 345 : 245)*scale,y:401*scale)
            }
        }
        .frame(width: 590*scale,height: 540*scale)
    }
}
