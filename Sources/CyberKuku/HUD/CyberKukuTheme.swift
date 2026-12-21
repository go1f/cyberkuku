import AppKit
import CoreText
import SwiftUI

/// CyberKuku 漫画星轨视觉系统：与小灰猫原画共用同一支炭黑蘸水笔、暖白漫画纸与朱砂印泥。
/// 彻底废除脏雾块与卡片框，依靠「漫画双轮廓描边（炭黑墨心 + 纸白外廓）」在黑 IDE 与白文档上同等锐利通透。
enum CyberKukuTheme {
    // MARK: - 字体注册（得意黑主标题 × 站酷快乐体猫语 × 系统无衬线线索）

    static let smileySansRegistered: Bool = {
        registerFontIfNeeded(name: "SmileySans-Oblique")
    }()

    static let comicFontRegistered: Bool = {
        registerFontIfNeeded(name: "ZCOOLKuaiLe-Regular")
    }()

    private static func registerFontIfNeeded(name: String) -> Bool {
        if NSFont(name: name, size: 20)?.fontName == name {
            return true
        }
        if let bundleURL = Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts") {
            CTFontManagerRegisterFontsForURL(bundleURL as CFURL, .process, nil)
            if NSFont(name: name, size: 20)?.fontName == name {
                return true
            }
        }
        // 兼容开发态独立渲染脚手架直接从工作区路径加载字体
        let fallbackURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("App/Assets/Fonts/\(name).ttf")
        if FileManager.default.fileExists(atPath: fallbackURL.path) {
            CTFontManagerRegisterFontsForURL(fallbackURL as CFURL, .process, nil)
            if NSFont(name: name, size: 20)?.fontName == name {
                return true
            }
        }
        return NSFont(name: name, size: 20) != nil
    }

    /// 动漫海报大字（恢复用户点名的「得意黑」），用于主任务与回程锚星的醒目标题。
    static func headline(size: CGFloat) -> Font {
        smileySansRegistered
            ? .custom("SmileySans-Oblique", fixedSize: size)
            : .system(size: size, weight: .heavy, design: .rounded)
    }

    /// 小灰猫发飙插话、拟声词与低频粤语旁白专用字体（站酷快乐体）。
    static func catVoice(size: CGFloat) -> Font {
        comicFontRegistered
            ? .custom("ZCOOLKuaiLe-Regular", fixedSize: size)
            : .system(size: size, weight: .heavy, design: .rounded)
    }

    /// 精准清晰的工作线索、应用名与失败降级胶囊字体。
    static func work(size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    /// 等宽数字（用于诊断统计、时长等）。
    static func data(size: CGFloat) -> Font {
        .system(size: size, weight: .medium, design: .monospaced)
    }

    // MARK: - 同一支漫画笔核心色板（与小灰猫原画 100% 同源）

    /// 炭黑漫画墨线（与小灰猫轮廓笔一致）。
    static let comicInk = Color(red: 0.11, green: 0.105, blue: 0.10)
    /// 次级炭墨（用于近期星站与次要文字）。
    static let secondaryInk = Color(red: 0.25, green: 0.23, blue: 0.215)
    /// 暖白漫画宣纸（与小灰猫底色、普通手绘气泡一致）。
    static let mangaPaper = Color(red: 0.985, green: 0.972, blue: 0.945)
    /// 朱砂印泥红（专用于「↩ 回到刚才」锚星、椅脚落点与发飙重音）。
    static let vermilion = Color(red: 0.87, green: 0.26, blue: 0.14)
    /// 深朱砂（压字与高对比强调）。
    static let deepVermilion = Color(red: 0.78, green: 0.19, blue: 0.10)
    /// 小灰猫暖灰毛色。
    static let catSlate = Color(red: 0.56, green: 0.545, blue: 0.525)
    /// 木椅暖赭色。
    static let chairWood = Color(red: 0.67, green: 0.51, blue: 0.35)
    /// 暮蓝铅笔色（用于副轨与天体阴影层次）。
    static let twilightSlate = Color(red: 0.36, green: 0.41, blue: 0.50)

    // 兼容现有 Interjection / 历史符号
    static let bubblePaper = mangaPaper
    static let bubbleInk = comicInk
    static let cardShadow = Color.black.opacity(0.20)
    static let paperTint = mangaPaper
    static let hairline = comicInk.opacity(0.22)

    /// 手绘天体星站色组：克制、谐调、全部源自小灰猫与漫画纸墨，拒绝廉价塑料彩虹球。
    struct StationTone {
        let wash: Color
        let shade: Color
        let accent: Color
    }

    static let stationTones: [StationTone] = [
        // 0: 暖灰猫毛 × 木椅赭
        StationTone(
            wash: Color(red: 0.89, green: 0.87, blue: 0.84),
            shade: Color(red: 0.62, green: 0.59, blue: 0.56),
            accent: chairWood
        ),
        // 1: 浅赭木纹 × 暖炭影
        StationTone(
            wash: Color(red: 0.94, green: 0.88, blue: 0.80),
            shade: Color(red: 0.72, green: 0.57, blue: 0.42),
            accent: vermilion
        ),
        // 2: 淡靛纸灰 × 暮蓝影
        StationTone(
            wash: Color(red: 0.87, green: 0.90, blue: 0.93),
            shade: Color(red: 0.47, green: 0.53, blue: 0.62),
            accent: twilightSlate
        ),
        // 3: 樱陶暖纸 × 浅朱砂
        StationTone(
            wash: Color(red: 0.96, green: 0.89, blue: 0.86),
            shade: Color(red: 0.78, green: 0.49, blue: 0.41),
            accent: vermilion
        )
    ]

    static func stationTone(for id: Int) -> StationTone {
        let idx = abs(id) % stationTones.count
        return stationTones[idx]
    }
}

/// 漫画双轮廓描边字：不铺脏雾团、不盖毛玻璃卡片。
/// 通过锐利的手剪纸白外廓 + 炭黑/朱砂墨心 + 微硬阴影，让文字直接像漫画手绘贴在黑 IDE 与白文档玻璃上。
struct MangaOutlinedText: View {
    let text: String
    let font: Font
    let fill: Color
    let outline: Color
    let strokeWidth: CGFloat
    let alignment: TextAlignment
    let lineLimit: Int
    let lineSpacing: CGFloat

    init(
        _ text: String,
        font: Font,
        fill: Color = CyberKukuTheme.comicInk,
        outline: Color = CyberKukuTheme.mangaPaper,
        strokeWidth: CGFloat = 2.6,
        alignment: TextAlignment = .trailing,
        lineLimit: Int = 2,
        lineSpacing: CGFloat = 1
    ) {
        self.text = text
        self.font = font
        self.fill = fill
        self.outline = outline
        self.strokeWidth = strokeWidth
        self.alignment = alignment
        self.lineLimit = lineLimit
        self.lineSpacing = lineSpacing
    }

    private static let ringAngles: [CGFloat] = [
        0, .pi / 6, .pi / 3, .pi / 2,
        2 * .pi / 3, 5 * .pi / 6, .pi, 7 * .pi / 6,
        4 * .pi / 3, 3 * .pi / 2, 5 * .pi / 3, 11 * .pi / 6
    ]

    private func baseText(_ color: Color) -> some View {
        Text(verbatim: text)
            .font(font)
            .foregroundStyle(color)
            .multilineTextAlignment(alignment)
            .lineLimit(lineLimit)
            .lineSpacing(lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        let pad = ceil(strokeWidth) + 4
        ZStack(alignment: alignment == .leading ? .leading : (alignment == .center ? .center : .trailing)) {
            // 极微硬落影（漫画剪贴立体感，非脏模糊云）
            baseText(CyberKukuTheme.comicInk.opacity(0.24))
                .offset(x: 1.4, y: 2.0)

            // 12 方向锐利纸白外廓（同时穿透深色 IDE 与密集白底文档）
            ForEach(0..<Self.ringAngles.count, id: \.self) { idx in
                let angle = Self.ringAngles[idx]
                baseText(outline)
                    .offset(x: cos(angle) * strokeWidth, y: sin(angle) * strokeWidth)
            }

            // 中环加固，杜绝斜体笔画缝隙漏出底字
            ForEach(0..<6, id: \.self) { idx in
                let angle = CGFloat(idx) * (.pi / 3)
                baseText(outline)
                    .offset(x: cos(angle) * (strokeWidth * 0.55), y: sin(angle) * (strokeWidth * 0.55))
            }

            // 炭黑或朱砂墨心
            baseText(fill)
        }
        // 外扩边距后一次性合并为单张 Metal 纹理，既彻底杜绝外廓裁剪，又将 20 层文字合成降为 1 层！
        .padding(pad)
        .drawingGroup(opaque: false, colorMode: .nonLinear)
        .padding(-pad)
    }
}

/// 漫画旁白手绘纸条：给 11–12pt 细小线索或按钮胶囊一个紧凑利落的纸墨贴条，拒绝大面积糊雾。
struct MangaPaperStrip<Content: View>: View {
    let fill: Color
    let stroke: Color
    let lineWidth: CGFloat
    let cornerRadius: CGFloat
    let tilt: Double
    let content: () -> Content

    init(
        fill: Color = CyberKukuTheme.mangaPaper,
        stroke: Color = CyberKukuTheme.comicInk,
        lineWidth: CGFloat = 1.35,
        cornerRadius: CGFloat = 5,
        tilt: Double = 0,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.fill = fill
        self.stroke = stroke
        self.lineWidth = lineWidth
        self.cornerRadius = cornerRadius
        self.tilt = tilt
        self.content = content
    }

    var body: some View {
        content()
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(CyberKukuTheme.comicInk.opacity(0.22))
                        .offset(x: 1.5, y: 2.0)
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(fill)
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(stroke, lineWidth: lineWidth)
                }
            }
            .rotationEffect(.degrees(tilt))
    }
}

/// 手绘朱砂/炭墨短托笔（用于椅脚着陆线与发飙大字底划）。
struct VermilionBrushStroke: View {
    var color: Color = CyberKukuTheme.vermilion
    var height: CGFloat = 5
    var paperBacked: Bool = true

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            guard w > 4, h > 1 else { return }

            var strokePath = Path()
            strokePath.move(to: CGPoint(x: 2, y: h * 0.62))
            strokePath.addCurve(
                to: CGPoint(x: w - 2, y: h * 0.44),
                control1: CGPoint(x: w * 0.30, y: h * 0.16),
                control2: CGPoint(x: w * 0.70, y: h * 0.84)
            )

            if paperBacked {
                ctx.stroke(
                    strokePath,
                    with: .color(CyberKukuTheme.mangaPaper),
                    style: StrokeStyle(lineWidth: h * 0.95 + 3.0, lineCap: .round)
                )
            }
            ctx.stroke(
                strokePath,
                with: .color(color),
                style: StrokeStyle(lineWidth: max(2.0, h * 0.68), lineCap: .round)
            )
            // 收笔墨锋小飞白
            var flick = Path()
            flick.move(to: CGPoint(x: w * 0.80, y: h * 0.70))
            flick.addQuadCurve(
                to: CGPoint(x: w - 1, y: h * 0.32),
                control: CGPoint(x: w * 0.92, y: h * 0.56)
            )
            ctx.stroke(
                flick,
                with: .color(color.opacity(0.65)),
                style: StrokeStyle(lineWidth: max(1.0, h * 0.28), lineCap: .round)
            )
        }
        .frame(height: max(height, 4))
        .drawingGroup(opaque: false, colorMode: .nonLinear)
    }
}
