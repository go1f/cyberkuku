import SwiftUI

/// 手绘漫画星球节点：与小灰猫共用同一支炭黑蘸水笔与暖白漫画纸。
/// 清晰区分三线身份：
/// - 未来（候选流星）：虚线手绘流星 + `?` + 拖尾；
/// - 当下（主星）：58pt 宽土星环手绘大主星（赛璐珞斜影 + 漫画排线）；
/// - 过去（锚星）：带手绘朱砂回归箭环的锚星（一眼识别刚才搁下的主线）。
struct HandDrawnPlanet: View {
    let taskID: Int
    let diameter: CGFloat
    let isActive: Bool
    let isPastAnchor: Bool
    let isFutureScout: Bool

    private var tone: CyberKukuTheme.StationTone {
        CyberKukuTheme.stationTone(for: taskID)
    }

    private var variant: Int {
        abs(taskID) % 4
    }

    private var canvasExtent: CGFloat {
        diameter * 2.25
    }

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let radius = diameter * 0.5
            let seed = Double(abs(taskID) * 31 + 7)
            let ink = CyberKukuTheme.comicInk
            let paper = CyberKukuTheme.mangaPaper
            let vermilion = CyberKukuTheme.vermilion

            if isFutureScout {
                drawFutureMeteor(ctx: &ctx, center: center, radius: radius, seed: seed, ink: ink, paper: paper)
                return
            }

            let bodyPath = organicCirclePath(center: center, radius: radius, seed: seed, wobble: max(0.65, radius * 0.048))

            // 1. 暖纸白剪贴外廓，穿透黑 IDE 与白文档
            ctx.stroke(
                bodyPath,
                with: .color(paper),
                style: StrokeStyle(lineWidth: max(4.6, diameter * 0.14), lineJoin: .round)
            )

            // 2. 后半段星环（主星默认带舒展土星环，气场最足）
            if isActive || variant == 0 {
                drawSaturnRing(ctx: &ctx, center: center, radius: radius, frontHalf: false, seed: seed, ink: ink, paper: paper, accent: isActive ? CyberKukuTheme.chairWood : tone.accent, wide: isActive)
            } else if variant == 3 {
                drawCrossedLoops(ctx: &ctx, center: center, radius: radius, frontHalf: false, ink: ink, paper: paper)
            }

            // 3. 星体本体（暖白漫画纸底 + 弯月赛璐珞阴面 + 漫画斜排线）
            ctx.fill(bodyPath, with: .color(isActive ? paper : tone.wash))

            ctx.drawLayer { layer in
                layer.clip(to: bodyPath)

                var cut = Path()
                cut.addEllipse(in: CGRect(
                    x: center.x - radius * 1.16,
                    y: center.y - radius * 1.22,
                    width: radius * 1.98,
                    height: radius * 1.98
                ))
                layer.fill(bodyPath, with: .color(isPastAnchor ? vermilion.opacity(0.20) : tone.shade.opacity(0.30)))
                layer.fill(cut, with: .color(isActive ? paper : tone.wash))

                var hatch = Path()
                let step = max(3.5, radius * 0.29)
                for i in 0..<5 {
                    let offset = CGFloat(i) * step
                    hatch.move(to: CGPoint(x: center.x + radius * 0.04 + offset * 0.55, y: center.y + radius * 1.08))
                    hatch.addLine(to: CGPoint(x: center.x + radius * 1.08, y: center.y + radius * 0.04 + offset * 0.55))
                }
                layer.stroke(
                    hatch,
                    with: .color((isPastAnchor ? vermilion : ink).opacity(0.30)),
                    style: StrokeStyle(lineWidth: 1.05, lineCap: .round)
                )

                if (isActive || variant == 1) && radius >= 11 {
                    let c1 = organicCirclePath(
                        center: CGPoint(x: center.x - radius * 0.30, y: center.y - radius * 0.08),
                        radius: radius * 0.21,
                        seed: seed + 11,
                        wobble: 0.4
                    )
                    let c2 = organicCirclePath(
                        center: CGPoint(x: center.x + radius * 0.14, y: center.y + radius * 0.30),
                        radius: radius * 0.13,
                        seed: seed + 23,
                        wobble: 0.3
                    )
                    layer.stroke(c1, with: .color(ink.opacity(0.55)), style: StrokeStyle(lineWidth: 1.2))
                    layer.stroke(c2, with: .color(ink.opacity(0.45)), style: StrokeStyle(lineWidth: 1.05))
                } else if variant == 3 && radius >= 9 {
                    let star = fourPointStarPath(center: CGPoint(x: center.x - radius * 0.14, y: center.y - radius * 0.12), outer: radius * 0.34, inner: radius * 0.12)
                    layer.fill(star, with: .color(isPastAnchor ? vermilion : ink.opacity(0.76)))
                }

                var gleam = Path()
                gleam.addArc(
                    center: center,
                    radius: radius * 0.68,
                    startAngle: .degrees(204),
                    endAngle: .degrees(248),
                    clockwise: false
                )
                layer.stroke(gleam, with: .color(.white.opacity(0.94)), style: StrokeStyle(lineWidth: max(1.4, radius * 0.11), lineCap: .round))
            }

            // 4. 炭黑 / 朱砂主外轮廓
            ctx.stroke(
                bodyPath,
                with: .color(isPastAnchor ? vermilion : ink),
                style: StrokeStyle(lineWidth: isActive ? 2.5 : (isPastAnchor ? 2.2 : 1.75), lineCap: .round, lineJoin: .round)
            )

            // 5. 前半段星环 / 卫星
            if isActive || variant == 0 {
                drawSaturnRing(ctx: &ctx, center: center, radius: radius, frontHalf: true, seed: seed, ink: ink, paper: paper, accent: isActive ? CyberKukuTheme.chairWood : tone.accent, wide: isActive)
            } else if variant == 2 && radius >= 8 {
                drawSatelliteLoop(ctx: &ctx, center: center, radius: radius, ink: ink, paper: paper, accent: isPastAnchor ? vermilion : tone.accent)
            } else if variant == 3 {
                drawCrossedLoops(ctx: &ctx, center: center, radius: radius, frontHalf: true, ink: ink, paper: paper)
            }

            // 6. 「过去」朱砂回环锚星专属箭头外环
            if isPastAnchor {
                drawVermilionReturnHalo(ctx: &ctx, center: center, radius: radius, vermilion: vermilion, paper: paper)
            }
        }
        .frame(width: canvasExtent, height: canvasExtent)
        .drawingGroup(opaque: false, colorMode: .nonLinear)
    }

    // MARK: - 手绘矢量原语

    private func organicCirclePath(center: CGPoint, radius: CGFloat, seed: Double, wobble: CGFloat) -> Path {
        let count = 26
        var pts: [CGPoint] = []
        pts.reserveCapacity(count)
        for i in 0..<count {
            let theta = Double(i) / Double(count) * Double.pi * 2
            let jitter = sin(theta * 3 + seed) * 0.55 + cos(theta * 5 - seed * 0.7) * 0.45
            let r = radius + CGFloat(jitter) * wobble
            pts.append(CGPoint(x: center.x + cos(theta) * r, y: center.y + sin(theta) * r))
        }
        var path = Path()
        guard let first = pts.first, let last = pts.last else { return path }
        let start = CGPoint(x: (last.x + first.x) * 0.5, y: (last.y + first.y) * 0.5)
        path.move(to: start)
        for i in 0..<count {
            let cur = pts[i]
            let nxt = pts[(i + 1) % count]
            let mid = CGPoint(x: (cur.x + nxt.x) * 0.5, y: (cur.y + nxt.y) * 0.5)
            path.addQuadCurve(to: mid, control: cur)
        }
        path.closeSubpath()
        return path
    }

    private func drawSaturnRing(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        frontHalf: Bool,
        seed: Double,
        ink: Color,
        paper: Color,
        accent: Color,
        wide: Bool
    ) {
        let rx = radius * (wide ? 1.78 : 1.66)
        let ry = radius * (wide ? 0.50 : 0.45)
        let tilt = -0.30
        let startAngle: Double = frontHalf ? -0.10 : Double.pi - 0.10
        let endAngle: Double = frontHalf ? Double.pi + 0.10 : Double.pi * 2 + 0.10
        let steps = 22

        var arc = Path()
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let a = startAngle + (endAngle - startAngle) * t
            let lx = cos(a) * rx
            let ly = sin(a) * ry + sin(a * 3 + seed) * 0.55
            let px = center.x + CGFloat(lx * cos(tilt) - ly * sin(tilt))
            let py = center.y + CGFloat(lx * sin(tilt) + ly * cos(tilt))
            if i == 0 { arc.move(to: CGPoint(x: px, y: py)) }
            else { arc.addLine(to: CGPoint(x: px, y: py)) }
        }

        ctx.stroke(arc, with: .color(paper), style: StrokeStyle(lineWidth: wide ? 5.8 : 4.4, lineCap: .round))
        ctx.stroke(arc, with: .color(accent.opacity(0.75)), style: StrokeStyle(lineWidth: wide ? 3.2 : 2.3, lineCap: .round))
        ctx.stroke(arc, with: .color(ink), style: StrokeStyle(lineWidth: wide ? 1.55 : 1.2, lineCap: .round))
    }

    private func drawSatelliteLoop(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        ink: Color,
        paper: Color,
        accent: Color
    ) {
        let rx = radius * 1.56
        let ry = radius * 0.72
        let tilt = 0.42
        var loop = Path()
        for i in 0...36 {
            let a = Double(i) / 36.0 * Double.pi * 2
            let lx = cos(a) * rx
            let ly = sin(a) * ry
            let px = center.x + CGFloat(lx * cos(tilt) - ly * sin(tilt))
            let py = center.y + CGFloat(lx * sin(tilt) + ly * cos(tilt))
            if i == 0 { loop.move(to: CGPoint(x: px, y: py)) }
            else { loop.addLine(to: CGPoint(x: px, y: py)) }
        }
        ctx.stroke(loop, with: .color(paper.opacity(0.88)), style: StrokeStyle(lineWidth: 2.8, lineCap: .round, dash: [3.2, 3.6]))
        ctx.stroke(loop, with: .color(ink.opacity(0.70)), style: StrokeStyle(lineWidth: 1.05, lineCap: .round, dash: [3.2, 3.6]))

        let satAngle = -0.65
        let slx = cos(satAngle) * rx
        let sly = sin(satAngle) * ry
        let satPos = CGPoint(
            x: center.x + CGFloat(slx * cos(tilt) - sly * sin(tilt)),
            y: center.y + CGFloat(slx * sin(tilt) + sly * cos(tilt))
        )
        let satR = max(2.8, radius * 0.24)
        let satRect = CGRect(x: satPos.x - satR, y: satPos.y - satR, width: satR * 2, height: satR * 2)
        ctx.stroke(Path(ellipseIn: satRect), with: .color(paper), style: StrokeStyle(lineWidth: 3.0))
        ctx.fill(Path(ellipseIn: satRect), with: .color(accent))
        ctx.stroke(Path(ellipseIn: satRect), with: .color(ink), style: StrokeStyle(lineWidth: 1.1))
    }

    private func drawCrossedLoops(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        frontHalf: Bool,
        ink: Color,
        paper: Color
    ) {
        let tilts: [Double] = [-0.52, 0.56]
        let startA: Double = frontHalf ? 0 : Double.pi
        let endA: Double = frontHalf ? Double.pi : Double.pi * 2
        for tilt in tilts {
            var arc = Path()
            let rx = radius * 1.48
            let ry = radius * 0.44
            for i in 0...18 {
                let a = startA + (endA - startA) * Double(i) / 18.0
                let lx = cos(a) * rx
                let ly = sin(a) * ry
                let px = center.x + CGFloat(lx * cos(tilt) - ly * sin(tilt))
                let py = center.y + CGFloat(lx * sin(tilt) + ly * cos(tilt))
                if i == 0 { arc.move(to: CGPoint(x: px, y: py)) }
                else { arc.addLine(to: CGPoint(x: px, y: py)) }
            }
            ctx.stroke(arc, with: .color(paper.opacity(0.88)), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))
            ctx.stroke(arc, with: .color(ink.opacity(0.70)), style: StrokeStyle(lineWidth: 1.0, lineCap: .round))
        }
    }

    private func drawVermilionReturnHalo(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        vermilion: Color,
        paper: Color
    ) {
        let haloR = radius + max(6.0, radius * 0.28)
        var ring = Path()
        ring.addArc(
            center: center,
            radius: haloR,
            startAngle: .degrees(-135),
            endAngle: .degrees(165),
            clockwise: false
        )
        ctx.stroke(ring, with: .color(paper), style: StrokeStyle(lineWidth: 5.0, lineCap: .round))
        ctx.stroke(ring, with: .color(vermilion), style: StrokeStyle(lineWidth: 2.25, lineCap: .round))

        let tipAngle = -135.0 * Double.pi / 180.0
        let tip = CGPoint(x: center.x + cos(tipAngle) * haloR, y: center.y + sin(tipAngle) * haloR)
        var arrow = Path()
        arrow.move(to: CGPoint(x: tip.x + 7.2, y: tip.y - 1.0))
        arrow.addLine(to: tip)
        arrow.addLine(to: CGPoint(x: tip.x + 1.0, y: tip.y + 7.4))
        ctx.stroke(arrow, with: .color(paper), style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
        ctx.stroke(arrow, with: .color(vermilion), style: StrokeStyle(lineWidth: 2.15, lineCap: .round, lineJoin: .round))
    }

    private func drawFutureMeteor(
        ctx: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        seed: Double,
        ink: Color,
        paper: Color
    ) {
        var tail = Path()
        tail.move(to: CGPoint(x: center.x - radius * 0.72, y: center.y - radius * 0.45))
        tail.addQuadCurve(
            to: CGPoint(x: center.x - radius * 2.2, y: center.y - radius * 1.25),
            control: CGPoint(x: center.x - radius * 1.5, y: center.y - radius * 0.65)
        )
        ctx.stroke(tail, with: .color(paper.opacity(0.92)), style: StrokeStyle(lineWidth: 3.4, lineCap: .round))
        ctx.stroke(tail, with: .color(ink.opacity(0.58)), style: StrokeStyle(lineWidth: 1.3, lineCap: .round, dash: [4.0, 3.0]))

        let dashedBody = organicCirclePath(center: center, radius: radius, seed: seed, wobble: 0.75)
        ctx.fill(dashedBody, with: .color(paper.opacity(0.96)))
        ctx.stroke(dashedBody, with: .color(paper), style: StrokeStyle(lineWidth: 4.0))
        ctx.stroke(dashedBody, with: .color(ink.opacity(0.85)), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, dash: [4.5, 3.2]))

        let q = ctx.resolve(
            Text(verbatim: "?")
                .font(CyberKukuTheme.catVoice(size: max(14, radius * 1.32)))
                .foregroundStyle(CyberKukuTheme.vermilion)
        )
        ctx.draw(q, at: CGPoint(x: center.x, y: center.y + 0.5), anchor: .center)
    }

    private func fourPointStarPath(center: CGPoint, outer: CGFloat, inner: CGFloat) -> Path {
        var p = Path()
        for i in 0..<8 {
            let a = Double(i) * Double.pi / 4.0 - Double.pi / 2.0
            let r = i.isMultiple(of: 2) ? outer : inner
            let pt = CGPoint(x: center.x + cos(a) * r, y: center.y + sin(a) * r)
            if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
        }
        p.closeSubpath()
        return p
    }
}
