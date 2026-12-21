import SwiftUI

/// 原版概念图大椭圆星轨几何（手绘漫画钢笔重制）：
/// 右停靠时，大圆弧在【左外侧】豪迈张开，把所有文字与小灰猫环抱在【圆圈内】！
/// 严格对齐原概念图坐标哲学：`rx = 408, ry = 246`，让「未来 → 当下 → 过去」沿大弧自然流转。
enum ComicOrbitPath {
    static let baseSize = CGSize(width: 500, height: 640)

    /// 原版概念图大椭圆弧（满屏纵深 93% + 上下弧端紧贴屏幕右边缘，彻底消除右侧留白；左停靠 100% 镜像）：
    /// - 顶端 `angle = -1.53` → `(496, 6)`（直抵右上屏边！）
    /// - 「未来」 `angle = -0.98` → `(269, 59)`
    /// - 「当下」 `angle = -0.08` → `(75, 295)`
    /// - 「过去」 `angle = +0.54` → `(136, 481)`
    /// - 「更早」 `angle = +1.04` → `(291, 591)`
    /// - 底端 `angle = +1.53` → `(496, 634)`（直抵右下屏边！）
    static func point(_ angle: Double, spread: CGFloat = 0, left: Bool) -> CGPoint {
        let cx: CGFloat = 514
        let cy: CGFloat = 320
        let rx: CGFloat = 440 + spread
        let ry: CGFloat = 314 + spread * 0.68
        let pt = CGPoint(
            x: cx - rx * CGFloat(cos(angle)),
            y: cy + ry * CGFloat(sin(angle))
        )
        return mirrorIfNeeded(pt, left: left)
    }

    static func mirrorIfNeeded(_ pt: CGPoint, left: Bool) -> CGPoint {
        left ? CGPoint(x: baseSize.width - pt.x, y: pt.y) : pt
    }
}

/// 手绘漫画大圆弧星轨层（V1.9 渲染调优版）：
/// - 静态手绘轨道层（纸白保护廓 + 有机收锋炭黑主弧 + 银河铁道副轨 + 朱砂过去弧）通过 `.drawingGroup()` 一次性离屏光栅化到 GPU 纹理，零逐帧重绘；
/// - 动态星尘层仅重绘 8 颗轻盈四角星 `✦`，原生 60fps 顺滑滑行，大幅降低 CPU/GPU 负载并彻底消除 24fps 顿挫感。
struct ComicOrbitArt: View {
    let left: Bool
    let hasPast: Bool
    let activeAngle: Double
    let pastAngle: Double
    let animate: Bool
    var staticTime: Double = 1.8

    var body: some View {
        ZStack {
            ComicOrbitTrackLayer(
                left: left,
                hasPast: hasPast,
                activeAngle: activeAngle,
                pastAngle: pastAngle
            )
            .drawingGroup(opaque: false, colorMode: .nonLinear)

            if animate {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                    ComicOrbitStarsLayer(
                        left: left,
                        time: timeline.date.timeIntervalSinceReferenceDate
                    )
                }
            } else {
                ComicOrbitStarsLayer(left: left, time: staticTime)
            }
        }
        .allowsHitTesting(false)
    }
}

/// 静态手绘轨道层：只随停靠侧与过去锚角变化重绘一次，随后由 Metal 纹理零成本复用。
private struct ComicOrbitTrackLayer: View, Equatable {
    let left: Bool
    let hasPast: Bool
    let activeAngle: Double
    let pastAngle: Double

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / ComicOrbitPath.baseSize.width
            let sy = size.height / ComicOrbitPath.baseSize.height
            let scale = min(sx, sy)
            func map(_ p: CGPoint) -> CGPoint {
                CGPoint(x: p.x * sx, y: p.y * sy)
            }

            let ink = CyberKukuTheme.comicInk
            let paper = CyberKukuTheme.mangaPaper
            let vermilion = CyberKukuTheme.vermilion

            let startAngle = -1.53
            let endAngle = 1.53

            // 1. 银河铁道极细外虚线副轨
            var subTrack = Path()
            let subSteps = 60
            for i in 0...subSteps {
                let frac = Double(i) / Double(subSteps)
                let a = -1.42 + 2.84 * frac
                let pt = map(ComicOrbitPath.point(a, spread: 16, left: left))
                if i == 0 { subTrack.move(to: pt) } else { subTrack.addLine(to: pt) }
            }
            ctx.stroke(
                subTrack,
                with: .color(paper.opacity(0.75)),
                style: StrokeStyle(lineWidth: 2.8 * scale, lineCap: .round, dash: [5.0 * scale, 8.5 * scale])
            )
            ctx.stroke(
                subTrack,
                with: .color(ink.opacity(0.32)),
                style: StrokeStyle(lineWidth: 1.0 * scale, lineCap: .round, dash: [5.0 * scale, 8.5 * scale])
            )

            // 2. 主手绘大圆弧星轨（纸白底廓 + 分段有机收锋炭黑墨线）
            let segments = 72
            var fullTrack = Path()
            var points: [CGPoint] = []
            points.reserveCapacity(segments + 1)
            for i in 0...segments {
                let frac = Double(i) / Double(segments)
                let a = startAngle + (endAngle - startAngle) * frac
                let wobble = CGFloat(sin(a * 11.0) * 0.9 + cos(a * 7.0) * 0.5)
                let pt = map(ComicOrbitPath.point(a, spread: wobble, left: left))
                points.append(pt)
                if i == 0 { fullTrack.move(to: pt) } else { fullTrack.addLine(to: pt) }
            }

            ctx.stroke(
                fullTrack,
                with: .color(paper.opacity(0.90)),
                style: StrokeStyle(lineWidth: 6.0 * scale, lineCap: .round, lineJoin: .round)
            )

            for i in 0..<segments {
                let frac = (Double(i) + 0.5) / Double(segments)
                let edgeFade = sin(frac * Double.pi)
                let w = max(0.85, 2.75 * CGFloat(0.40 + 0.68 * edgeFade)) * scale
                let opacity = 0.22 + 0.74 * edgeFade
                var seg = Path()
                seg.move(to: points[i])
                seg.addLine(to: points[i + 1])
                ctx.stroke(seg, with: .color(ink.opacity(opacity)), style: StrokeStyle(lineWidth: w, lineCap: .round))
            }

            // 3. 当下 ↔ 过去 之间的手绘朱砂弧段
            if hasPast && pastAngle > activeAngle + 0.08 {
                var tieArc = Path()
                let tieSteps = 26
                for i in 0...tieSteps {
                    let frac = Double(i) / Double(tieSteps)
                    let a = activeAngle + (pastAngle - activeAngle) * frac
                    let bulge = CGFloat(sin(frac * Double.pi) * -13.0)
                    let pt = map(ComicOrbitPath.point(a, spread: bulge, left: left))
                    if i == 0 { tieArc.move(to: pt) } else { tieArc.addLine(to: pt) }
                }
                ctx.stroke(
                    tieArc,
                    with: .color(paper.opacity(0.94)),
                    style: StrokeStyle(lineWidth: 4.4 * scale, lineCap: .round, dash: [6.0 * scale, 6.0 * scale])
                )
                ctx.stroke(
                    tieArc,
                    with: .color(vermilion.opacity(0.92)),
                    style: StrokeStyle(lineWidth: 2.0 * scale, lineCap: .round, dash: [6.0 * scale, 6.0 * scale])
                )
            }
        }
    }
}

/// 轻盈 60fps 动态星尘层：每帧只绘制 8 颗极小矢量四角星与微墨星点。
private struct ComicOrbitStarsLayer: View {
    let left: Bool
    let time: Double

    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / ComicOrbitPath.baseSize.width
            let sy = size.height / ComicOrbitPath.baseSize.height
            let scale = min(sx, sy)
            func map(_ p: CGPoint) -> CGPoint {
                CGPoint(x: p.x * sx, y: p.y * sy)
            }

            let ink = CyberKukuTheme.comicInk
            let paper = CyberKukuTheme.mangaPaper
            let vermilion = CyberKukuTheme.vermilion

            let starCount = 8
            for idx in 0..<starCount {
                let speed = 0.012 + Double(idx % 3) * 0.004
                let raw = (Double(idx) / Double(starCount) + time * speed).truncatingRemainder(dividingBy: 1.0)
                let a = -1.40 + raw * 2.80
                let spread = CGFloat((idx.isMultiple(of: 2) ? 1 : -1) * (15 + (idx % 3) * 9))
                let center = map(ComicOrbitPath.point(a, spread: spread, left: left))

                let twinkle = 0.72 + 0.28 * sin(time * 2.2 + Double(idx) * 1.7)
                let edgeAlpha = sin(raw * Double.pi)
                let alpha = twinkle * edgeAlpha
                guard alpha > 0.16 else { continue }

                if idx.isMultiple(of: 2) {
                    let outer = CGFloat(6.6 + Double(idx % 3) * 1.6) * scale * CGFloat(0.88 + 0.18 * twinkle)
                    let inner = outer * 0.29
                    let star = fourPointStarPath(center: center, outer: outer, inner: inner)
                    ctx.stroke(star, with: .color(paper.opacity(alpha)), style: StrokeStyle(lineWidth: 2.8 * scale, lineJoin: .round))
                    ctx.fill(star, with: .color((idx == 2 ? vermilion : ink).opacity(alpha * 0.92)))
                } else {
                    let r = CGFloat(2.3 + Double(idx % 2) * 0.8) * scale
                    let dot = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                    ctx.stroke(dot, with: .color(paper.opacity(alpha)), style: StrokeStyle(lineWidth: 2.4 * scale))
                    ctx.fill(dot, with: .color(ink.opacity(alpha * 0.76)))
                }
            }
        }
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
