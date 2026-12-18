import SwiftUI

private extension Color {
    init(rgb: Int) {
        self.init(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

/// The study uses a 1280×800 desktop. Only draw its right-hand crescent.
struct OrbitArt: View {
    var active: Color
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Canvas { ctx, _ in
            ctx.translateBy(x: -485, y: -50)
            ctx.scaleBy(x: 0.84, y: 0.8333)
            let line = Color(rgb: scheme == .dark ? 0xf2d6a8 : 0x356859)
            let pearl = Color(rgb: 0xfff8df)
            func curve(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, _ e: CGPoint, _ f: CGPoint, _ g: CGPoint) -> Path {
                Path { p in
                    p.move(to:a)
                    p.addCurve(to:d,control1:b,control2:c)
                    p.addCurve(to:g,control1:e,control2:f)
                }
            }
            var silk = curve(.init(x:1377,y:112),.init(x:1060,y:27),.init(x:665,y:146),.init(x:656,y:363),
                             .init(x:645,y:596),.init(x:979,y:721),.init(x:1359,y:638))
            silk.addCurve(to:.init(x:690,y:307),control1:.init(x:1044,y:691),control2:.init(x:603,y:565))
            silk.addCurve(to:.init(x:1377,y:112),control1:.init(x:740,y:143),control2:.init(x:1066,y:57))
            ctx.fill(silk, with:.linearGradient(Gradient(colors:[.clear, Color(rgb:0xffab46).opacity(0.45),pearl.opacity(0.8),Color(rgb:0x58a391).opacity(0.4),.clear]), startPoint:.init(x:820,y:100),endPoint:.init(x:980,y:680)))
            let outer = curve(.init(x:1320,y:103),.init(x:913,y:-1),.init(x:547,y:238),.init(x:645,y:458),
                              .init(x:719,y:618),.init(x:1003,y:733),.init(x:1328,y:650))
            let dots = curve(.init(x:1306,y:87),.init(x:1000,y:69),.init(x:615,y:204),.init(x:634,y:402),
                             .init(x:656,y:628),.init(x:1002,y:696),.init(x:1328,y:675))
            ctx.stroke(outer, with:.color(pearl.opacity(0.89)), lineWidth:2)
            ctx.stroke(dots, with:.color(line.opacity(0.5)),style:StrokeStyle(lineWidth:1.7,lineCap:.round,dash:[1,8]))
            func point(_ angle: Double, _ d: Double = 0) -> CGPoint {
                CGPoint(x:1130-(470+d)*cos(angle),y:384+(286+0.6*d)*sin(angle))
            }
            var marks = Path()
            for i in stride(from:1,through:92,by:3) {
                let angle = -1.58 + Double(i)*0.035
                marks.move(to:point(angle,12))
                marks.addLine(to:point(angle,i%6 == 1 ? 21 : 16))
            }
            ctx.stroke(marks,with:.color(line.opacity(0.58)),lineWidth:1.15)
            ctx.stroke(Path(ellipseIn:CGRect(x:660,y:98,width:940,height:572)),with:.color(line.opacity(0.62)),lineWidth:2)
            for d in [0.0,7.0] {
                var arc = Path()
                let range = d == 0 ? -42...16 : -34...2
                arc.move(to:point(Double(range.lowerBound)/100,d))
                for i in range { arc.addLine(to:point(Double(i)/100,d)) }
                ctx.stroke(arc,with:.color(active),lineWidth:d == 0 ? 3.5 : 1.6)
            }
            let seed = point(0.095)
            ctx.fill(Path(ellipseIn:CGRect(x:seed.x-5,y:seed.y-5,width:10,height:10)),with:.color(pearl))
            for star in [CGPoint(x:729,y:232),CGPoint(x:754,y:570),CGPoint(x:1081,y:667)] {
                var p = Path()
                p.move(to:CGPoint(x:star.x,y:star.y-11))
                for (x,y) in [(9,0),(0,11),(-9,0),(0,-11)] {
                    p.addQuadCurve(to:CGPoint(x:star.x+CGFloat(x),y:star.y+CGFloat(y)),control:star)
                }
                ctx.fill(p,with:.color(pearl))
            }
        }
        .mask(LinearGradient(colors:[.black,.black,.clear],startPoint:UnitPoint(x:0.74,y:0.5),endPoint:.trailing))
    }
}

struct Marble: View {
    let id: Int
    let diameter: CGFloat
    static let palette = [
        [0xfff0bc,0xffa24a,0xed532c,0xa72c1a,0xff8056],
        [0xfffce0,0x90d8bd,0x208977,0x075348,0x70c8a8],
        [0xfffdd7,0xffe582,0xeea423,0xb56018,0xffca65],
        [0xffebf0,0xffb4b7,0xe26679,0x9a3f57,0xf99598]
    ]
    var body: some View {
        let stops = zip(Self.palette[id % 4], [0.0,0.34,0.74,0.95,1]).map { Gradient.Stop(color:Color(rgb:$0),location:$1) }
        Circle().fill(RadialGradient(gradient:Gradient(stops:stops),center:UnitPoint(x:0.26,y:0.16),startRadius:0,endRadius:diameter*0.92))
            .overlay { Circle().inset(by:diameter*0.14).trim(from:0.59,to:0.69).stroke(.white.opacity(0.8),style:StrokeStyle(lineWidth:diameter*0.055,lineCap:.round)) }
            .frame(width:diameter,height:diameter)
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
        let x = (464.2-394.8*cos(angle))*(1-fold) + edgeX*(fold-rest) + 576*rest
        let y = (270+238*sin(angle))*(1-fold) + (172+row*64)*(fold-rest) + (240+row*19)*rest
        content.position(x:left ? 590-x : x,y:y)
    }
}
