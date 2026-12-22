import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController {
    private(set) var window: NSWindow?

    func show<Content: View>(_ content: @autoclosure () -> Content, activate: Bool = true) {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 750, height: 550),
                                  styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "Mokuku 设置"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.contentMinSize = NSSize(width: 620, height: 460)
            window.isReleasedWhenClosed = false
            let view = NSHostingView(rootView: content())
            view.sizingOptions = []
            window.contentView = view
            window.center()
            self.window = window
        }
        if activate {
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        }
    }

    func close() {
        window?.close()
        window?.contentView = nil
        window = nil
    }
}

struct SettingsForm<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
    }
}

struct MokukuSettingsView: View {
    @ObservedObject var host: CompanionHost
    @ObservedObject private var extensions: ExtensionManager
    @ObservedObject private var updater: AppUpdater
    @Environment(\.colorScheme) private var colorScheme

    init(host: CompanionHost) {
        self.host = host
        self.extensions = host.extensions
        self.updater = host.updater
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 208)
                .background { Rectangle().fill(.regularMaterial).ignoresSafeArea(edges: .vertical) }
            Divider().ignoresSafeArea(edges: .vertical)
            VStack(spacing: 0) {
                pageHeader
                    .padding(.top, -18)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .background { Color(nsColor: .controlBackgroundColor).ignoresSafeArea(edges: .vertical) }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                sidebarRow("伙伴", symbol: "pawprint", page: .companion)
                sidebarRow("拓展", symbol: "puzzlepiece.extension", page: .extensions)
                let configurable = extensions.enabledEntries.filter {
                    extensions.active[$0.id]?.configuration != nil || extensions.active[$0.id]?.artwork != nil
                }
                if !configurable.isEmpty {
                    Text("插件配置")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 10)
                        .padding(.top, 16)
                        .padding(.bottom, 3)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(configurable) { entry in
                        let symbol = entry.symbol.isEmpty ? "puzzlepiece.extension" : entry.symbol
                        sidebarRow(entry.title, symbol: symbol, page: .configuration(entry.id))
                    }
                }
            }
            .padding(10)
        }
    }

    private func sidebarRow(_ title: String, symbol: String, page: CompanionHost.SettingsPage) -> some View {
        let selected = host.settingsPage == page || (page == .companion && host.settingsPage == .updates)
        return Button {
            host.settingsPage = page
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .symbolRenderingMode(.monochrome)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 23, height: 23)
                    .accessibilityHidden(true)
                Text(title)
                    .fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(selected ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var pageHeader: some View {
        HStack(spacing: 10) {
            if host.settingsPage == .updates {
                Button {
                    host.settingsPage = .companion
                } label: {
                    Label("返回伙伴", systemImage: "chevron.left").labelStyle(.iconOnly)
                }
            }
            Text(pageTitle).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
        }
        .padding(.horizontal, 20)
        .frame(height: 38)
    }

    private var pageTitle: String {
        switch host.settingsPage ?? .companion {
        case .companion: "伙伴"
        case .updates: "软件更新"
        case .extensions: "拓展"
        case .configuration(let id): extensions.enabledEntries.first { $0.id == id }?.title ?? "插件配置"
        }
    }

    @ViewBuilder private var detail: some View {
        switch host.settingsPage ?? .companion {
        case .companion:
            companionSettings
        case .updates:
            AppUpdateSettingsView(updater: updater)
        case .extensions:
            ExtensionsSettings(manager: extensions)
        case .configuration(let id):
            if let instance = extensions.active[id] {
                if let configuration = instance.configuration {
                    configuration().id(id)
                } else if let artwork = instance.artwork {
                    artworkPreview(artwork)
                }
            }
        }
    }

    private var companionSettings: some View {
        SettingsForm {
            Section {
                companionHeroStage
            }

            Section {
                HStack(alignment: .top, spacing: 10) {
                    GestureGuideCard(
                        symbol: "sidebar.right",
                        title: "拖到屏边",
                        detail: "自动收纳，靠近探头"
                    )
                    GestureGuideCard(
                        symbol: "sparkles",
                        title: "右键伙伴",
                        detail: "展开星轨，一秒纠偏"
                    )
                    GestureGuideCard(
                        symbol: "video",
                        title: "双击伙伴",
                        detail: "快速查看坐姿画面"
                    )
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 2)
            }

            Section("桌面形象") {
                Picker("切换形象", selection: Binding(get: { host.appearance.selectedID }, set: { id in
                    if let artwork = host.availableArtwork.first(where: { $0.id == id }) { host.adopt(artwork) }
                })) {
                    ForEach(host.availableArtwork) { Text($0.title).tag($0.id) }
                }
            }

            Section("应用") {
                Button {
                    host.settingsPage = .extensions
                } label: {
                    HStack(spacing: 8) {
                        Text("拓展与插件")
                        Spacer()
                        let enabledCount = extensions.enabledEntries.count
                        Text(enabledCount > 0 ? "已启用 \(enabledCount) 项" : "未启用")
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                            .foregroundStyle(enabledCount > 0 ? MokukuTheme.vermilion : .secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(
                                (enabledCount > 0 ? MokukuTheme.vermilion.opacity(0.11) : Color.primary.opacity(0.06)),
                                in: Capsule()
                            )
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(action: host.showUpdateSettings) {
                    HStack(spacing: 8) {
                        Text("软件更新")
                        Spacer()
                        if let available = updater.available {
                            Text("有新版 \(available.version)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(MokukuTheme.vermilion)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(MokukuTheme.vermilion.opacity(0.11), in: Capsule())
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var companionHeroStage: some View {
        HStack(alignment: .center, spacing: 18) {
            CompanionStagePortrait(
                lastPetTime: host.lastCompanionPetTime,
                onPet: { host.petCompanionInSettings() }
            )

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Mokuku")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(.primary)
                    Text("墨咕")
                        .font(MokukuTheme.catVoice(size: 13.5))
                        .foregroundStyle(MokukuTheme.vermilion)
                    Text(host.appVersionSummary)
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                        .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.75))
                    Spacer(minLength: 0)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        host.petCompanionInSettings()
                    } label: {
                        Text(host.currentCompanionQuip)
                            .font(MokukuTheme.catVoice(size: 14))
                            .foregroundStyle(MokukuTheme.comicInk)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 19)
                            .padding(.trailing, 13)
                            .padding(.vertical, 8)
                            .background {
                                ZStack {
                                    MangaSpeechBubbleShape()
                                        .fill(MokukuTheme.comicInk.opacity(colorScheme == .dark ? 0.38 : 0.14))
                                        .offset(x: 1.5, y: 2)
                                    MangaSpeechBubbleShape()
                                        .fill(MokukuTheme.mangaPaper)
                                    MangaSpeechBubbleShape()
                                        .stroke(
                                            MokukuTheme.comicInk,
                                            style: StrokeStyle(lineWidth: 1.3, lineCap: .round, lineJoin: .round)
                                        )
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("小灰猫说：\(host.currentCompanionQuip)")
                    .accessibilityHint("轻点换一句")

                    Text("轻点墨咕逗它说话")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 10)
                }

                activeCapabilitiesBar
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var activeCapabilitiesBar: some View {
        if extensions.enabledEntries.isEmpty {
            Button {
                host.settingsPage = .extensions
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(MokukuTheme.vermilion)
                    Text("去开启内置插件 →")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(MokukuTheme.vermilion.opacity(0.10), in: Capsule())
                .overlay(Capsule().stroke(MokukuTheme.vermilion.opacity(0.28), lineWidth: 0.8))
            }
            .buttonStyle(.plain)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(extensions.enabledEntries) { entry in
                        let hasConfig = extensions.active[entry.id]?.configuration != nil
                            || extensions.active[entry.id]?.artwork != nil
                        let symbol = entry.symbol.isEmpty ? "puzzlepiece.extension" : entry.symbol
                        Button {
                            host.settingsPage = hasConfig ? .configuration(entry.id) : .extensions
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: symbol)
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(MokukuTheme.vermilion)
                                Text(entry.title)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4.5)
                            .background(Color.primary.opacity(0.055), in: Capsule())
                            .overlay(Capsule().stroke(Color.primary.opacity(0.08), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 1)
            }
        }
    }

    private func artworkPreview(_ artwork: CompanionArtwork) -> some View {
        VStack(spacing: 14) {
            if let draw = artwork.draw {
                let image = NSImage(size: NSSize(width: 140, height: 100), flipped: false) { rect in
                    draw(rect.insetBy(dx: 12, dy: 12))
                    return true
                }
                Image(nsImage: image).accessibilityHidden(true)
            }
            Text(artwork.title).font(.headline)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
private enum CompanionStageArtwork {
    static let image: NSImage? = {
        if let url = Bundle.main.url(forResource: "Companion", withExtension: "png"),
           let prepared = preparedImage(from: url) {
            return prepared
        }
        if let cg = CatCompanionView.catArtwork {
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        let devURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("App/Assets/Companion.png")
        return preparedImage(from: devURL)
    }()

    private static func preparedImage(from url: URL) -> NSImage? {
        guard let raw = NSImage(contentsOf: url) else { return nil }
        guard let cg = raw.cgImage(forProposedRect: nil, context: nil, hints: nil),
              cg.width >= 760, cg.height >= 950,
              let cropped = cg.cropping(to: CGRect(x: 220, y: 40, width: 540, height: 910))?
                  .copy(maskingColorComponents: [245, 255, 245, 255, 245, 255]),
              let ctx = CGContext(
                  data: nil,
                  width: cropped.width,
                  height: cropped.height,
                  bitsPerComponent: 8,
                  bytesPerRow: cropped.width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return raw
        }
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
        guard let resolved = ctx.makeImage() else { return raw }
        return NSImage(cgImage: resolved, size: NSSize(width: resolved.width, height: resolved.height))
    }
}

@MainActor
private struct CompanionStagePortrait: View {
    let lastPetTime: TimeInterval
    let onPet: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var cardBackdrop: some View {
        let strokeOpacity = colorScheme == .dark ? 0.70 : 0.14
        let shadowOpacity = colorScheme == .dark ? 0.28 : 0.05
        return RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(MokukuTheme.mangaPaper)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(MokukuTheme.comicInk.opacity(strokeOpacity), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(shadowOpacity), radius: 4, y: 2)
    }

    @ViewBuilder
    private func catFigure(artwork: NSImage?) -> some View {
        if reduceMotion {
            CompanionCatSprite(artwork: artwork, scale: 1.0, yOffset: 0)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                let mod = (t.truncatingRemainder(dividingBy: 5.0) + 5.0).truncatingRemainder(dividingBy: 5.0)
                let breath = 0.5 - 0.5 * cos((mod / 5.0) * 2.0 * .pi)
                let petElapsed = t - lastPetTime
                let hop = (petElapsed >= 0 && petElapsed < 0.36) ? sin((petElapsed / 0.36) * .pi) : 0
                CompanionCatSprite(
                    artwork: artwork,
                    scale: CGFloat(1.0 + 0.02 * breath + 0.03 * hop),
                    yOffset: CGFloat(-0.8 * breath - 3.5 * hop)
                )
            }
        }
    }

    var body: some View {
        let artwork = CompanionStageArtwork.image
        return Button(action: onPet) {
            ZStack(alignment: .bottom) {
                cardBackdrop

                VermilionBrushStroke(color: MokukuTheme.vermilion, height: 5.5, paperBacked: false)
                    .frame(width: 68)
                    .padding(.bottom, 10)
                    .accessibilityHidden(true)

                catFigure(artwork: artwork)
                    .padding(.bottom, 12)
            }
            .frame(width: 102, height: 118)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("轻点墨咕逗它说话")
        .accessibilityLabel("墨咕小灰猫")
        .accessibilityHint("轻点逗墨咕说话")
    }
}

private struct CompanionCatSprite: View {
    let artwork: NSImage?
    let scale: CGFloat
    let yOffset: CGFloat

    var body: some View {
        if let artwork {
            Image(nsImage: artwork)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(height: 88)
                .scaleEffect(x: scale, y: scale, anchor: .bottom)
                .offset(y: yOffset)
        } else {
            Image(systemName: "cat.fill")
                .font(.system(size: 40))
                .foregroundStyle(MokukuTheme.catSlate)
                .scaleEffect(x: scale, y: scale, anchor: .bottom)
                .offset(y: yOffset)
                .padding(.bottom, 16)
        }
    }
}

private struct MangaSpeechBubbleShape: Shape {
    var cornerRadius: CGFloat = 10
    var tailWidth: CGFloat = 7
    var tailHeight: CGFloat = 10
    var tailYFraction: CGFloat = 0.46

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, max(0, (rect.width - tailWidth) / 2), max(0, rect.height / 2))
        let left = rect.minX + tailWidth
        let right = rect.maxX
        let top = rect.minY
        let bottom = rect.maxY

        var p = Path()
        p.move(to: CGPoint(x: left + r, y: top))
        p.addLine(to: CGPoint(x: right - r, y: top))
        p.addArc(
            center: CGPoint(x: right - r, y: top + r),
            radius: r,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: right, y: bottom - r))
        p.addArc(
            center: CGPoint(x: right - r, y: bottom - r),
            radius: r,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: left + r, y: bottom))
        p.addArc(
            center: CGPoint(x: left + r, y: bottom - r),
            radius: r,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )

        let safeMin = top + r
        let safeMax = bottom - r
        if safeMax - safeMin >= 4 {
            let half = min(tailHeight / 2, (safeMax - safeMin) / 2)
            let midY = min(max(top + rect.height * tailYFraction, safeMin + half), safeMax - half)
            p.addLine(to: CGPoint(x: left, y: midY + half))
            p.addLine(to: CGPoint(x: rect.minX, y: midY))
            p.addLine(to: CGPoint(x: left, y: midY - half))
        }

        p.addLine(to: CGPoint(x: left, y: top + r))
        p.addArc(
            center: CGPoint(x: left + r, y: top + r),
            radius: r,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )
        p.closeSubpath()
        return p
    }
}

private struct GestureGuideCard: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(MokukuTheme.vermilion)
                    .frame(width: 22, height: 22)
                    .background(
                        MokukuTheme.vermilion.opacity(0.11),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                    .accessibilityHidden(true)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 11)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct ExtensionsSettings: View {
    @ObservedObject var manager: ExtensionManager

    var body: some View {
        SettingsForm {
            Section("已安装") {
                if manager.installedEntries.isEmpty {
                    Text(
                        manager.availableBuiltInEntries.isEmpty
                            ? "还没有安装插件"
                            : "还没有启用插件，可在下方离线一键启用内置插件。"
                    )
                    .foregroundStyle(.secondary)
                }
                ForEach(manager.installedEntries) { entry in
                    Toggle(isOn: Binding(get: { manager.installed[entry.id] == true }, set: {
                        manager.setEnabled($0, for: entry.id)
                    })) { extensionLabel(entry, showBuiltInBadge: entry.builtIn) }
                    .toggleStyle(.switch)
                }
            }

            if !manager.availableBuiltInEntries.isEmpty {
                Section("内置插件（离线可用）") {
                    ForEach(manager.availableBuiltInEntries) { entry in
                        LabeledContent {
                            Button("启用") { manager.installAndEnable(entry.id) }
                                .buttonStyle(.borderedProminent)
                                .accessibilityLabel("启用" + entry.title)
                        } label: {
                            extensionLabel(entry)
                        }
                    }
                }
            }

            Section("插件商店") {
                if manager.catalogStatus == .loading {
                    ProgressView("正在读取商店…").controlSize(.small)
                }
                if manager.catalogStatus == .failed {
                    Text("离线模式：内置插件可直接启用；远程插件商店暂不可用。")
                        .foregroundStyle(.secondary)
                }
                if manager.catalogStatus == .loaded && manager.remoteCatalogEntries.isEmpty {
                    Text(
                        manager.builtInEntries.isEmpty
                            ? "暂无适用于当前版本的插件。"
                            : "当前版本暂无额外远端插件，内置插件均可离线使用。"
                    )
                    .foregroundStyle(.secondary)
                }
                ForEach(manager.remoteCatalogEntries) { entry in
                    LabeledContent {
                        if manager.installed[entry.id] != nil {
                            Text("已导入").foregroundStyle(.secondary)
                        } else {
                            Button("导入") { manager.install(entry.id) }
                                .accessibilityLabel("导入" + entry.title)
                        }
                    } label: { extensionLabel(entry) }
                }
                Button("刷新商店") { manager.requestCatalog() }
                    .disabled(manager.catalogStatus == .loading)
            }
        }
    }

    private func extensionLabel(_ entry: ExtensionRegistration, showBuiltInBadge: Bool = false) -> some View {
        let symbol = entry.symbol.isEmpty ? "puzzlepiece.extension" : entry.symbol
        return Label {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.title)
                    if showBuiltInBadge {
                        Text("内置")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                }
                if !entry.detail.isEmpty {
                    Text(entry.detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        } icon: {
            Image(systemName: symbol)
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(.primary)
                .frame(width: 20, height: 20)
        }
    }
}
