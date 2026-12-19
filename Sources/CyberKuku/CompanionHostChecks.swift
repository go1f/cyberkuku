import AppKit
import SwiftUI
import PostureCore

@MainActor
enum CompanionHostChecks {
    static func run() {
        let app = NSApplication.shared
        Task { @MainActor in
            do {
                try await check()
                print("PASS extensions: background catalog, preview shortcut, native menus, settings routes, artwork and restart")
                exit(0)
            } catch {
                fputs("Extension check failed: \(error)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    private struct CheckFailure: LocalizedError {
        let detail: String
        var errorDescription: String? { detail }
    }

    private static func require(_ condition: @autoclosure () -> Bool,
                                _ detail: String = "Unexpected host state", line: UInt = #line) throws {
        guard condition() else { throw CheckFailure(detail: "Line \(line): \(detail)") }
    }

    private static func check() async throws {
        let valid = await WindowReader.check()
        try require(valid)
        try checkHUD()
        let suite = "cyberkuku.check." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let pureCatalog = Data(#"{"schema":1,"extensions":[{"id":"posture","apiVersion":1},{"id":"test-boat","apiVersion":1},{"id":"unknown","apiVersion":1}]}"#.utf8)
        let catalog = try ExtensionCatalog.decode(pureCatalog)
        let duplicate = Data(#"{"schema":1,"extensions":[{"id":"posture","apiVersion":1},{"id":"posture","apiVersion":1}]}"#.utf8)
        try require((try? ExtensionCatalog.decode(duplicate)) == nil)
        let posture = PostureExtension.registration
        var oldOutput: BubbleOutput?
        var allowPreview = true
        var previewsOpened = 0
        let tracked = ExtensionRegistration(id: posture.id, title: posture.title, detail: posture.detail, symbol: posture.symbol) {
            oldOutput = $0.bubbles
            var instance = posture.activate($0)
            instance.openWindow = { previewsOpened += 1 }
            instance.allowsCompanionShortcut = { allowPreview }
            return instance
        }
        let boat = ExtensionRegistration(id: "test-boat", title: "纸船", detail: "", symbol: "sailboat") { _ in
            ActiveExtension(artwork: CompanionArtwork(id: "test-boat", title: "纸船") { rect in
                let sail = NSBezierPath()
                sail.move(to: CGPoint(x: rect.minX, y: rect.minY))
                sail.line(to: CGPoint(x: rect.midX, y: rect.maxY))
                sail.line(to: CGPoint(x: rect.maxX, y: rect.minY))
                sail.close()
                NSColor.windowBackgroundColor.setFill()
                sail.fill()
            })
        }
        let host = CompanionHost(registrations: [tracked, boat], defaults: defaults, presentsOnScreen: false,
                                 fetchCatalog: { try await Task.sleep(for: .milliseconds(75)); return catalog })
        let extensions = host.extensions
        try require(extensions.installedEntries.isEmpty && host.availableArtwork.map(\.id) == ["cat"])
        try require(host.statusMenu.minimumWidth >= 200 && host.statusMenu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["设置…", "退出 CyberKuku"])
        extensions.install(posture.id)
        try require(extensions.installed.isEmpty)

        host.settingsPage = .extensions
        let refresh = extensions.requestCatalog(onlyIfIdle: true)!
        host.settingsPage = .companion
        host.settingsPage = .extensions
        try require(extensions.catalog.isEmpty && host.settingsPage == .extensions)
        await refresh.value
        try require(extensions.requestCatalog(onlyIfIdle: true) == nil)
        try require(extensions.catalogStatus == .loaded && extensions.catalog.map(\.id) == ["posture", "test-boat"])
        extensions.install(posture.id)
        try require(extensions.installed[posture.id] == false && extensions.active[posture.id] == nil)
        extensions.setEnabled(true, for: posture.id)
        let submenu = host.statusMenu.item(withTitle: posture.title)!.submenu!
        try require(submenu.items.first?.title == "打开监测窗口" && submenu.items.allSatisfy { $0.view == nil })
        host.output.onOpenMonitor()
        try require(previewsOpened == 1)
        allowPreview = false
        host.output.onOpenMonitor()
        try require(previewsOpened == 1)
        host.openPrimaryWindow()
        try require(previewsOpened == 2)
        let settingsItem = host.statusMenu.item(withTitle: "设置…")!
        try require(NSApp.sendAction(settingsItem.action!, to: settingsItem.target, from: settingsItem))
        let window = host.settingsWindow!
        window.contentView?.layoutSubtreeIfNeeded()
        try require(window.styleMask.contains(.fullSizeContentView), "Settings must extend into the title bar")
        host.showUpdateSettings()
        try require(host.settingsPage == .updates && host.settingsWindow === window)
        let pluginSettings = submenu.item(withTitle: "坐姿设置…")!
        try require(NSApp.sendAction(pluginSettings.action!, to: pluginSettings.target, from: pluginSettings))
        try require(host.settingsWindow === window && host.settingsPage == .configuration(posture.id))
        if let path = ProcessInfo.processInfo.environment["CYBERKUKU_SETTINGS_RENDER_DIR"] {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (page, filename) in [(CompanionHost.SettingsPage.companion, "companion"),
                                     (.extensions, "extensions"), (.updates, "updates"), (.configuration(posture.id), "posture")] {
                host.settingsPage = page
                if filename == "posture" { window.setContentSize(NSSize(width: 750, height: 855)) }
                try await Task.sleep(for: .milliseconds(80))
                if let view = window.contentView {
                    view.layoutSubtreeIfNeeded()
                    if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                        view.cacheDisplay(in: view.bounds, to: bitmap)
                        try bitmap.representation(using: .png, properties: [:])?
                            .write(to: folder.appendingPathComponent(filename + ".png"))
                    }
                }
            }
        }

        let sample = BubbleSnapshot(alerts: [
            BubbleMessage(id: "head", title: "", message: "头向左扶正", seconds: 5, recovering: false)
        ], ongoingIDs: ["head"])
        oldOutput!.publish(sample)
        func activeIDs() -> [String] { host.output.snapshot["activeAlertIDs"] as? [String] ?? [] }
        try require(activeIDs() == ["posture/head"])
        extensions.setEnabled(false, for: posture.id)
        oldOutput!.publish(sample)
        try require(activeIDs().isEmpty && host.settingsPage == .extensions && host.statusMenu.item(withTitle: posture.title) == nil)

        extensions.install(boat.id)
        try require(host.availableArtwork.map(\.id) == ["cat"])
        extensions.setEnabled(true, for: boat.id)
        try require(host.availableArtwork.map(\.id) == ["cat", "test-boat"] && host.appearance.selectedID == "test-boat")
        host.adopt(.cat)
        try require(host.appearance.selectedID == "cat")
        host.adopt(host.availableArtwork[1])
        host.shutdown()

        let restored = CompanionHost(registrations: [tracked, boat], defaults: defaults, presentsOnScreen: false,
                                     fetchCatalog: { throw ExtensionCatalog.CatalogError.unavailable })
        await restored.extensions.requestCatalog()?.value
        try require(restored.extensions.catalogStatus == .failed)
        try require(restored.appearance.selectedID == "test-boat" && restored.extensions.installed[posture.id] == false)
        restored.extensions.setEnabled(false, for: boat.id)
        try require(restored.availableArtwork.map(\.id) == ["cat"] && restored.appearance.selectedID == "cat")
        restored.shutdown()
    }

    private static func checkHUD() throws {
        var trace = FocusTrace()
        let task = FocusItem("预览", "青屿付款期限.pdf")
        let finance = FocusItem("飞书", "青屿付款期限 · 财务确认 - 飞书")
        let deck = FocusItem("Keynote", "青屿新品提案")
        trace.observe(task, at: 0)
        trace.observe(finance, at: 3)
        trace.observe(finance, at: 4)
        try require(trace.items.count == 1 && trace.current == finance && trace.started == 0)
        trace.observe(deck, at: 6)
        trace.observe(deck, at: 7)
        try require(trace.candidate != nil && trace.current == finance)
        trace.observe(finance, at: 7.5)
        try require(trace.candidate == nil)
        trace.observe(deck, at: 9)
        trace.observe(deck, at: 11)
        try require(trace.items.map(\.id) == [1,0])
        trace.observe(task, at: 12)
        trace.observe(task, at: 13)
        try require(trace.items.count == 2 && trace.items.last?.candidate == true)
        trace.observe(task, at: 14)
        try require(trace.items.map(\.id) == [0,1] && trace.items[0].resumed && trace.items[0].note.contains("财务确认"))
        try require(FocusItem("A", "CK-123 改布局").matches(FocusItem("B", "fix ck-123")))
        try require(!FocusItem("A", "CK-125 改布局").matches(FocusItem("B", "CK-123 改布局")))
        try require(!FocusItem("A", "青屿付款期限").matches(FocusItem("B", "青屿新品提案")))
        try require(FocusItem("A", "\u{2063}青屿付款期限 - 飞书云文档").matches(task))
        let file = FocusItem("Sublime Text", "/tmp/QA57/CyberKuku 更新说明.txt — Sublime Text (UNREGISTERED)")
        try require(file.subject == "CyberKuku 更新说明.txt")
        try require(file.matches(FocusItem("Chrome", "CyberKuku 更新说明 - Google Chrome")))
        try require(!file.matches(FocusItem("TextEdit", "桌面伙伴安装指南.txt")))
        let project = FocusItem("Google Chrome", "go1f/cyberkuku")
        let alternate = FocusItem("Microsoft Edge", "GitHub - go1f/cyberkuku · GitHub")
        var browsers = FocusTrace()
        for (step, sample) in [project, alternate, FocusItem("Microsoft Edge", "Apple"), alternate].enumerated() {
            let start = Double(step * 5)
            browsers.observe(sample, at: start)
            browsers.observe(sample, at: start + 3)
            try require(browsers.items.first?.id == [0,0,1,0][step])
        }
        try require(browsers.items.first?.note == "上次停在 Microsoft Edge")
        try require(HUDRehearsal.frame(8).last?.candidate == true && HUDRehearsal.frame(24).isEmpty)
        let screen = CGRect(x: -1440, y: 112, width: 1440, height: 873)
        for left in [true, false] {
            let rect = HUDLayout.frame(in: screen, left: left)
            try require(screen.contains(rect))
            try require(left ? rect.minX == screen.minX : rect.maxX == screen.maxX)
            try require(rect.width <= screen.width / 4)
        }
        try require(Interjection.lines("头向左扶正") == ["头向左","扶正"])
        try require(Interjection.lines("放松下颌") == ["放松","下颌"])
        for phase: OrbitPhase in [.open, .edge, .quiet] {
            let l = CompanionPerch(phase: phase, left: true, speaking: false)
            let r = CompanionPerch(phase: phase, left: false, speaking: false)
            try require(l.center.x + r.center.x == HUDLayout.size.width)
            try require(l.center.y == r.center.y)
            try require(screen.contains(l.position(in: HUDLayout.frame(in: screen, left: true))))
        }
        let suite = "CyberKuku.Orbit.Check." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let pet = DesktopPetController(defaults: defaults, presentsOnScreen: false, coveredDisplays: { [] })
        pet.setEnabled(true)
        defer { pet.shutdown() }
        let hud = KukuHUD(companion: pet)
        hud.start()
        hud.toggleDemo()
        try require(hud.panel.isVisible && hud.panel.ignoresMouseEvents && !hud.panel.isKeyWindow)
        pet.present([], text: "双肩放平")
        try require(hud.message == "双肩放平" && pet.visibleReminderMessages == ["双肩放平"])
        pet.present([], text: "双肩放平")
        try require(hud.message == "双肩放平")
        pet.hideBubbles()
        try require(hud.message == nil)
        pet.present([], text: "放松下颌")
        try require(hud.message == nil && pet.visibleReminderMessages == ["放松下颌"])
        hud.stop()
        try require(!hud.panel.isVisible)
        pet.present([], text: "头向左扶正")
        try require(hud.message == nil && !hud.panel.isVisible)
        if Bundle.main.bundleURL.pathExtension == "app" {
            try require(HUDTypography.available)
        }
        try require(HUDView.lines("确认付款期限") == ["确认","付款期限"])
        try require(trace.items.last?.canReturn == true)
        trace.resume(1, at: 17)
        try require(trace.current == deck && trace.started == 17)
        try require(HUDRehearsal.frame(14).last?.canReturn == true)
        if let path = ProcessInfo.processInfo.environment["CYBERKUKU_HUD_RENDER"] {
            let preview = HUDView(items: HUDRehearsal.frame(14), demo: true)
            try NativeViewRender.png(preview, size: HUDLayout.size, to: URL(fileURLWithPath: path))
            let desktop = CGRect(x: 0, y: 0, width: 1280, height: 800)
            let frame = HUDLayout.frame(in: desktop, left: false)
            // Composite the real AppKit companion only for offscreen review.
            // Production always uses its interactive panel, never an image in HUDView.
            for (suffix, line, scheme): (String, String?, ColorScheme) in [
                ("full",nil,.light), ("comic","双肩放平",.light), ("night",nil,.dark),
                ("turn","头向右扶正",.dark)
            ] {
                let perch = CompanionPerch(phase: .open, left: false, speaking: line != nil)
                let scale = frame.height / HUDLayout.size.height * perch.scale
                let center = perch.position(in: frame)
                let petSize = PetPlacement.companionSize.applying(.init(scaleX: scale, y: scale))
                let cat = CatCompanionView(frame: CGRect(origin: .zero, size: petSize))
                cat.face(true, animated: false)
                let image = NSImage(size: petSize, flipped: false) { _ in
                    cat.draw(cat.bounds)
                    return true
                }
                let full = ZStack {
                    HUDView(items: HUDRehearsal.frame(14), demo: true, canvas: frame.size,
                            interruption: line, perched: true)
                        .environment(\.colorScheme, scheme)
                        .position(x: frame.midX, y: desktop.height - frame.midY)
                    Image(nsImage: image).resizable().frame(width: petSize.width,height: petSize.height)
                        .position(x: center.x, y: desktop.height - center.y)
                }
                try NativeViewRender.png(full, size: desktop.size, to: URL(fileURLWithPath: path + "." + suffix + ".png"))
            }
            let pair = HStack(spacing: 0) {
                ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                    preview.padding(24)
                        .background(LinearGradient(colors: scheme == .dark ? [.black, .gray] : [.white, Color(white: 0.82)],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing))
                        .environment(\.colorScheme, scheme)
                }
            }
            let size = CGSize(width: (HUDLayout.size.width + 48) * 2, height: HUDLayout.size.height + 48)
            try NativeViewRender.png(pair, size: size, to: URL(fileURLWithPath: path + ".pair.png"))
        }
    }
}
