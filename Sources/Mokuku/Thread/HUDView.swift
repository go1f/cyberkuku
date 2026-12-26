import SwiftUI

// MARK: - 极简两态契约：大圆弧展开（未来·当下·过去）↔ 收拢归还小灰猫原本对话框

enum HUDPhase: Equatable, Sendable {
    /// 展开大半径手绘星轨：大圆弧在左外侧，未来/当下/过去三件主线在圆圈内，小灰猫跟在主标题末尾。
    case open
    /// 收拢伴随态：隐藏星轨画布（零空星球），小灰猫回到桌边用原版手绘漫画对话框温柔提示「过去做的事」。
    case folded
}

// MARK: - 概念图原生大半径几何布局真相源

enum HUDLayout {
    static let baseSize = ComicOrbitPath.baseSize // 500 × 640

    /// 占满屏幕纵向视野（约 93% 可用高度）且紧贴右/左侧边缘，彻底消除右侧空带。
    static func frame(in area: CGRect, left: Bool) -> CGRect {
        let targetH = max(460, floor(area.height * 0.93))
        let maxW = max(360, floor(area.width * 0.56))
        let scale = max(0.78, min(targetH / baseSize.height, maxW / baseSize.width))
        let width = round(baseSize.width * scale)
        let height = round(baseSize.height * scale)

        let x = left ? area.minX : (area.maxX - width)
        let preferredY = area.midY - height * 0.5
        let minY = area.minY + 4
        let maxY = max(minY, area.maxY - height - 4)
        let y = min(maxY, max(minY, round(preferredY)))
        return CGRect(x: round(x), y: y, width: width, height: height)
    }

    /// 鼠标移近退透至 0.06 的感应区（外扩 24pt，靠近即刻透视）。
    static func softYieldRegion(in canvasFrame: CGRect) -> CGRect {
        canvasFrame.insetBy(dx: -24, dy: -24)
    }

    /// 展开态小灰猫的停靠位：**动态紧跟在主标题文字末尾、紧靠屏幕边缘不留死白带**！
    /// 收拢态（`.folded`）返回 `nil`，小灰猫自然回到桌面原位吹出漫画对话框。
    static func companionPerch(
        phase: HUDPhase,
        left: Bool,
        title: String,
        taskID: Int
    ) -> (center: CGPoint, scale: CGFloat)? {
        guard phase == .open else { return nil }
        let nudgeY = CGFloat((abs(taskID) % 3) - 1) * 3.0
        let short = compactTitle(title, maxUnits: 7.5)
        let estimatedWidth = short.reduce(CGFloat(0)) { acc, ch in
            acc + (ch.isASCII ? 20 : 35)
        }
        let labelStartX: CGFloat = 144 // 主星(75) + 半径(29) + 呼吸距(40)
        let titleEndX = labelStartX + min(246, max(110, estimatedWidth))
        // 右侧边缘在 500，猫半宽 ~48 → 最大中心 452（紧贴右边缘 0 留白！）
        let catX = min(452, max(374, titleEndX + 54))
        let base = CGPoint(x: catX, y: 282 + nudgeY)
        return (ComicOrbitPath.mirrorIfNeeded(base, left: left), 0.88)
    }

    /// 语义感知文字精简器：拒绝机械硬截半个词！
    /// 1) 剥离前导角标、年份季度与文件扩展名；
    /// 2) 按结构分隔符（`·`/`-`/`/`/`：`）选最高信息量核心段；
    /// 3) 按中文并列连词（`与`/`和`/`及`）在自然词组处收口，不留丑陋半词与省略号；
    /// 4) 按中英文真实视觉宽度（汉字 1.0，ASCII 0.55）收口，绝不腰斩英文单词。
    static func compactTitle(_ raw: String, maxUnits: Double) -> String {
        var s = raw
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }

        // 1. 去前导方括号/圆括号角标（如 "[WIP] "、"【定稿】"、"(3) "）
        while let range = s.range(of: #"^(?:【[^】]{1,10}】|\[[^\]]{1,12}\]|\(\d+\))\s*"#, options: .regularExpression) {
            let trimmed = String(s[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { break }
            s = trimmed
        }

        // 去前导日期/季度噪声（如 "2026 Q4 "、"2026-12-21 "）
        if let range = s.range(of: #"^(?:20\d{2}(?:[-/.]\d{1,2}(?:[-/.]\d{1,2})?|\s*Q[1-4])?)\s+"#, options: .regularExpression) {
            let rest = String(s[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if visualUnits(rest) >= 3.0 { s = rest }
        }

        // 去常见文件扩展名（保留纯文件名核心词）
        for ext in [".pdf", ".docx", ".doc", ".pptx", ".ppt", ".xlsx", ".xls", ".key", ".md", ".txt", ".swift", ".tsx", ".ts", ".js", ".py", ".json", ".html"] {
            if s.lowercased().hasSuffix(ext) && s.count > ext.count + 2 {
                s = String(s.dropLast(ext.count))
                break
            }
        }

        if visualUnits(s) <= maxUnits { return s }

        // 2. 按强结构分隔符取核心主段（跳过纯应用名壳子，保留真正干活的主题）
        let appShells: Set<String> = ["飞书", "飞书云文档", "Lark", "Chrome", "Google Chrome", "Safari", "Edge", "VS Code", "Xcode", "微信", "DSH", "DeepSeek Harness", "Qoder", "Cursor", "Antigravity", "Keynote", "Finder", "预览"]
        let normalized = s
            .replacingOccurrences(of: " — ", with: " | ")
            .replacingOccurrences(of: " – ", with: " | ")
            .replacingOccurrences(of: " - ", with: " | ")
            .replacingOccurrences(of: " · ", with: " | ")
            .replacingOccurrences(of: " / ", with: " | ")
            .replacingOccurrences(of: "：", with: " | ")
        let segments = normalized
            .components(separatedBy: " | ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if segments.count > 1 {
            let meaningful = segments.filter { !appShells.contains($0) }
            if let best = meaningful.first(where: { visualUnits($0) >= 3.0 && visualUnits($0) <= maxUnits }) {
                return best
            }
            if let primary = meaningful.first ?? segments.first, !primary.isEmpty {
                s = primary
            }
        }

        if visualUnits(s) <= maxUnits { return s }

        // 3. 中文并列连词自然切口（如「校对上线公告与灰度排期」→「校对上线公告」，完整动宾词组无省略号！）
        for conj in ["以及", "与", "和", "及", "、"] {
            if let range = s.range(of: conj) {
                let head = String(s[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                if visualUnits(head) >= 3.5 && visualUnits(head) <= maxUnits {
                    return head
                }
            }
        }

        // 4. 按视觉宽度安全收口（不腰斩英文单词）
        let budget = max(2.5, maxUnits - 0.8)
        var acc = 0.0
        var out = ""
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            let w = charVisualUnits(ch)
            if acc + w > budget { break }
            out.append(ch)
            acc += w
            i += 1
        }
        // 若刚好停在英文单词半截，退回该词起始空格处
        if i < chars.count, chars[i].isASCII && chars[i].isLetter,
           let lastSpace = out.lastIndex(of: " "), out.distance(from: out.startIndex, to: lastSpace) >= 3 {
            out = String(out[..<lastSpace])
        }
        out = out.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·-_/：:，,")))
        return out.isEmpty ? String(s.prefix(4)) : out + "…"
    }

    static func visualUnits(_ text: String) -> Double {
        text.reduce(0.0) { $0 + charVisualUnits($1) }
    }

    private static func charVisualUnits(_ ch: Character) -> Double {
        if ch == " " { return 0.35 }
        return ch.isASCII ? 0.56 : 1.0
    }

    struct NodeSpec: Identifiable {
        enum TimelineRole: Equatable {
            case future   // 未来（刚冒头/待接手的新事）
            case present  // 当下（当前专注主线）
            case past     // 过去（刚才被打断待回的主线）
            case earlier  // 更早过去（仅在无未来占位时补足最多 3 项）
        }

        let id: Int
        let task: ContextTask
        let role: TimelineRole
        let angle: Double
        let stationCenter: CGPoint
        let stationDiameter: CGFloat
        let labelRect: CGRect
    }

    /// 永远在线助记最多 3 件主线：未来 · 当下 · 过去（文字全部抱在圆圈内！）。
    static func nodeSpecs(for snapshot: ContextSnapshot, left: Bool) -> [NodeSpec] {
        var specs: [NodeSpec] = []

        // 1. 未来（顶部大圆弧内侧：新冒头的候选任务，贴近右边缘不留白）
        if let candidate = snapshot.candidate {
            let angle = -0.98
            let station = ComicOrbitPath.point(angle, left: false)
            let diameter: CGFloat = 28
            let labelLeft = station.x + diameter * 0.5 + 20
            let labelW = max(120, 492 - labelLeft)
            let labelRectRight = CGRect(x: labelLeft, y: station.y - 26, width: labelW, height: 52)
            specs.append(NodeSpec(
                id: candidate.id,
                task: candidate,
                role: .future,
                angle: angle,
                stationCenter: ComicOrbitPath.mirrorIfNeeded(station, left: left),
                stationDiameter: diameter,
                labelRect: mirrorRectIfNeeded(labelRectRight, left: left)
            ))
        }

        // 2. 当下（正中最左大弧顶：58pt 主星 + 圈内 44pt 得意黑主标题，末尾紧跟贴边小灰猫！）
        if let current = snapshot.current {
            let angle = -0.08
            let station = ComicOrbitPath.point(angle, left: false)
            let diameter: CGFloat = 58
            let labelLeft = station.x + diameter * 0.5 + 40
            let labelRight: CGFloat = 398
            let labelRectRight = CGRect(x: labelLeft, y: station.y - 52, width: max(140, labelRight - labelLeft), height: 108)
            specs.append(NodeSpec(
                id: current.id,
                task: current,
                role: .present,
                angle: angle,
                stationCenter: ComicOrbitPath.mirrorIfNeeded(station, left: left),
                stationDiameter: diameter,
                labelRect: mirrorRectIfNeeded(labelRectRight, left: left)
            ))
        }

        // 3. 过去（下方弧位：38pt 朱砂回环锚星 + 圈内 28pt 朱砂得意黑，直抵右缘）
        if let primary = snapshot.primaryReturn {
            let angle = 0.54
            let station = ComicOrbitPath.point(angle, left: false)
            let diameter: CGFloat = 38
            let labelLeft = station.x + diameter * 0.5 + 22
            let labelRectRight = CGRect(x: labelLeft, y: station.y - 30, width: max(140, 492 - labelLeft), height: 60)
            specs.append(NodeSpec(
                id: primary.id,
                task: primary,
                role: .past,
                angle: angle,
                stationCenter: ComicOrbitPath.mirrorIfNeeded(station, left: left),
                stationDiameter: diameter,
                labelRect: mirrorRectIfNeeded(labelRectRight, left: left)
            ))
        }

        // 4. 更早过去（仅在总数还没满 3 件时补齐第 3 项，绝不超过 3 项并行！）
        if specs.count < 3, let third = snapshot.recent.first {
            let angle = 1.04
            let station = ComicOrbitPath.point(angle, left: false)
            let diameter: CGFloat = 24
            let labelLeft = station.x + diameter * 0.5 + 18
            let labelRectRight = CGRect(x: labelLeft, y: station.y - 20, width: max(120, 492 - labelLeft), height: 42)
            specs.append(NodeSpec(
                id: third.id,
                task: third,
                role: .earlier,
                angle: angle,
                stationCenter: ComicOrbitPath.mirrorIfNeeded(station, left: left),
                stationDiameter: diameter,
                labelRect: mirrorRectIfNeeded(labelRectRight, left: left)
            ))
        }

        return specs
    }

    private static func mirrorRectIfNeeded(_ rect: CGRect, left: Bool) -> CGRect {
        guard left, !rect.isEmpty else { return rect }
        return CGRect(
            x: baseSize.width - rect.maxX,
            y: rect.minY,
            width: rect.width,
            height: rect.height
        )
    }
}

// MARK: - 主视图：文字在圆圈内、小灰猫跟在标题末尾的大半径手绘星轨

struct HUDOrbitView: View {
    let snapshot: ContextSnapshot
    let left: Bool
    let demo: Bool
    var animateStars: Bool = true
    var staticTime: Double = 1.8
    /// 眼睛 × 脑子跨插件共鸣触发的温柔短旁白（如离座归来时的「返嚟啦？」），优先于默认粤语旁白。
    var resonanceAside: String? = nil

    /// 低频粤语冷幽默旁白（满 3 线并行时偶尔轻冒一句）
    private static let cantoneseAsides = ["慢慢嚟…", "又插队？", "唔准抽水"]

    var body: some View {
        GeometryReader { geo in
            let sx = geo.size.width / HUDLayout.baseSize.width
            let sy = geo.size.height / HUDLayout.baseSize.height
            let scale = min(sx, sy)
            let specs = HUDLayout.nodeSpecs(for: snapshot, left: left)
            let activeAngle = specs.first(where: { $0.role == .present })?.angle ?? -0.10
            let pastAngle = specs.first(where: { $0.role == .past })?.angle ?? 0.54
            let hasPast = specs.contains(where: { $0.role == .past })

            ZStack(alignment: .topLeading) {
                // 1. 大半径手绘漫画星轨（左外侧大圆弧抱住右侧圈内空间）
                ComicOrbitArt(
                    left: left,
                    hasPast: hasPast,
                    activeAngle: activeAngle,
                    pastAngle: pastAngle,
                    animate: animateStars,
                    staticTime: staticTime
                )

                // 2. 贯穿主标题下方直抵小灰猫木椅脚下的手绘朱砂承托弧笔！
                if let currentSpec = specs.first(where: { $0.role == .present }),
                   let perch = HUDLayout.companionPerch(phase: .open, left: left, title: currentSpec.task.displayTitle, taskID: currentSpec.id) {
                    let startX = left ? (perch.center.x - 42) : (currentSpec.labelRect.minX)
                    let endX = left ? currentSpec.labelRect.maxX : (perch.center.x + 42)
                    let lineY = perch.center.y + 44
                    VermilionBrushStroke(color: MokukuTheme.vermilion, height: 6.5 * scale, paperBacked: true)
                        .frame(width: max(80, abs(endX - startX)) * sx)
                        .position(x: (startX + endX) * 0.5 * sx, y: lineY * sy)
                }

                // 3. 星球与圈内大字（未来 · 当下 · 过去）
                ForEach(specs) { spec in
                    HandDrawnPlanet(
                        taskID: spec.id,
                        diameter: spec.stationDiameter * scale,
                        isActive: spec.role == .present,
                        isPastAnchor: spec.role == .past,
                        isFutureScout: spec.role == .future
                    )
                    .position(x: spec.stationCenter.x * sx, y: spec.stationCenter.y * sy)

                    insideCircleLabel(spec: spec, sx: sx, sy: sy, scale: scale)
                }

                // 4. 圆弧右下呼吸区手写粤语旁白（离座归来/接返主线共鸣旁白优先，其次满 3 线并行轻冒一句）
                if let asideText = resolvedAside(specCount: specs.count) {
                    let pos = ComicOrbitPath.mirrorIfNeeded(CGPoint(x: 426, y: 526), left: left)
                    MangaOutlinedText(
                        "「\(asideText)」",
                        font: MokukuTheme.catVoice(size: resonanceAside == nil ? 14.5 * scale : 16.5 * scale),
                        fill: resonanceAside == nil ? MokukuTheme.secondaryInk.opacity(0.88) : MokukuTheme.vermilion,
                        outline: MokukuTheme.mangaPaper,
                        strokeWidth: 2.5 * scale,
                        alignment: .center,
                        lineLimit: 1
                    )
                    .rotationEffect(.degrees(left ? 4 : -4))
                    .position(x: pos.x * sx, y: pos.y * sy)
                }

                // 演示小角标
                if demo {
                    let pos = ComicOrbitPath.mirrorIfNeeded(CGPoint(x: 470, y: 20), left: left)
                    MangaPaperStrip(
                        fill: MokukuTheme.vermilion,
                        stroke: MokukuTheme.comicInk,
                        lineWidth: 1.2 * scale,
                        cornerRadius: 4 * scale,
                        tilt: left ? 3 : -3
                    ) {
                        Text(verbatim: "演示")
                            .font(MokukuTheme.work(size: 10.5 * scale, weight: .bold))
                            .foregroundStyle(MokukuTheme.mangaPaper)
                            .padding(.horizontal, 6.5 * scale)
                            .padding(.vertical, 2 * scale)
                    }
                    .position(x: pos.x * sx, y: pos.y * sy)
                }
            }
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func insideCircleLabel(spec: HUDLayout.NodeSpec, sx: CGFloat, sy: CGFloat, scale: CGFloat) -> some View {
        let rect = CGRect(
            x: spec.labelRect.minX * sx,
            y: spec.labelRect.minY * sy,
            width: spec.labelRect.width * sx,
            height: spec.labelRect.height * sy
        )
        // 右停靠时文字在圆圈内（星球右侧），左对齐从星球往小灰猫延展；左停靠镜像为右对齐！
        let hAlign: HorizontalAlignment = left ? .trailing : .leading
        let tAlign: TextAlignment = left ? .trailing : .leading
        let boxAlign: Alignment = left ? .trailing : .leading

        Group {
            switch spec.role {
            case .future:
                VStack(alignment: hAlign, spacing: 2 * scale) {
                    timelineTag("未来 · 冒头", accent: true, scale: scale)
                    MangaOutlinedText(
                        HUDLayout.compactTitle(spec.task.displayTitle, maxUnits: 7.0) + "？",
                        font: MokukuTheme.headline(size: 21 * scale),
                        fill: MokukuTheme.secondaryInk,
                        outline: MokukuTheme.mangaPaper,
                        strokeWidth: 2.6 * scale,
                        alignment: tAlign,
                        lineLimit: 1
                    )
                }
                .frame(width: rect.width, height: rect.height, alignment: boxAlign)

            case .present:
                VStack(alignment: hAlign, spacing: 3 * scale) {
                    timelineTag("当下", accent: false, scale: scale)
                    // 44pt 超大得意黑！文字在圆圈内紧跟主星，末尾紧挨贴边坐着木椅的小灰猫！
                    MangaOutlinedText(
                        HUDLayout.compactTitle(spec.task.displayTitle, maxUnits: 7.5),
                        font: MokukuTheme.headline(size: 44 * scale),
                        fill: MokukuTheme.comicInk,
                        outline: MokukuTheme.mangaPaper,
                        strokeWidth: 4.0 * scale,
                        alignment: tAlign,
                        lineLimit: 2,
                        lineSpacing: 0
                    )
                }
                .frame(width: rect.width, height: rect.height, alignment: boxAlign)

            case .past:
                VStack(alignment: hAlign, spacing: 3 * scale) {
                    timelineTag("过去 ↩", accent: true, scale: scale)
                    MangaOutlinedText(
                        HUDLayout.compactTitle(spec.task.displayTitle, maxUnits: 8.5),
                        font: MokukuTheme.headline(size: 28 * scale),
                        fill: MokukuTheme.vermilion,
                        outline: MokukuTheme.mangaPaper,
                        strokeWidth: 3.1 * scale,
                        alignment: tAlign,
                        lineLimit: 1
                    )
                }
                .frame(width: rect.width, height: rect.height, alignment: boxAlign)

            case .earlier:
                MangaOutlinedText(
                    HUDLayout.compactTitle(spec.task.displayTitle, maxUnits: 7.5),
                    font: MokukuTheme.headline(size: 20 * scale),
                    fill: MokukuTheme.comicInk.opacity(0.84),
                    outline: MokukuTheme.mangaPaper,
                    strokeWidth: 2.5 * scale,
                    alignment: tAlign,
                    lineLimit: 1
                )
                .frame(width: rect.width, height: rect.height, alignment: boxAlign)
            }
        }
        .position(x: rect.midX, y: rect.midY)
    }

    private func resolvedAside(specCount: Int) -> String? {
        if let custom = resonanceAside?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        guard specCount >= 3 else { return nil }
        return Self.cantoneseAsides[abs(snapshot.revision) % Self.cantoneseAsides.count]
    }

    private func timelineTag(_ label: String, accent: Bool, scale: CGFloat) -> some View {
        MangaOutlinedText(
            label,
            font: MokukuTheme.work(size: 11.5 * scale, weight: .bold),
            fill: accent ? MokukuTheme.vermilion : MokukuTheme.secondaryInk,
            outline: MokukuTheme.mangaPaper,
            strokeWidth: 2.0 * scale,
            alignment: left ? .trailing : .leading,
            lineLimit: 1
        )
    }
}
