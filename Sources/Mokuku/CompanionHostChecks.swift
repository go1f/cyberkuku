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
        let eventSourceValid = ContextEventSource.check()
        try require(eventSourceValid, "ContextEventSource.check failed")
        let engineValid = await ContextEngine.check()
        try require(engineValid, "ContextEngine.check failed")
        let semanticValid = await SemanticWorker.check()
        try require(semanticValid, "SemanticWorker.check failed")
        try require(MotionCoordinator.check(), "MotionCoordinator.check failed")
        try require(PostureExtension.registration.builtIn && PostureExtension.registration.symbol == "figure.seated.side")
        try require(MokukuThread.registration.builtIn && MokukuThread.registration.id == "thread" && MokukuThread.registration.title == "刚才干嘛来着？" && MokukuThread.registration.symbol == "sparkles")
        try await checkHUD()
        let suite = "mokuku.check." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let pureCatalog = Data(#"{"schema":1,"extensions":[{"id":"posture","apiVersion":1},{"id":"thread","apiVersion":1},{"id":"test-boat","apiVersion":1},{"id":"unknown","apiVersion":1}]}"#.utf8)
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
        try require(host.statusMenu.minimumWidth >= 200 && host.statusMenu.items.filter { !$0.isSeparatorItem }.map(\.title) == ["设置…", "退出 Mokuku"])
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
        if let path = ProcessInfo.processInfo.environment["MOKUKU_SETTINGS_RENDER_DIR"] {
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
        let firstQuip = restored.currentCompanionQuip
        restored.petCompanionInSettings()
        try require(restored.currentCompanionQuip != firstQuip, "Petting companion should advance quip")
        restored.shutdown()

        // 离线内置插件直开核验（远程商店失败时仍可秒启内置插件）
        let offlineSuite = "mokuku.offline." + UUID().uuidString
        let offlineDefaults = UserDefaults(suiteName: offlineSuite)!
        defer { offlineDefaults.removePersistentDomain(forName: offlineSuite) }
        let offlineThread = MokukuThread.registration
        let offlinePosture = ExtensionRegistration(
            id: posture.id, title: posture.title, detail: posture.detail, symbol: posture.symbol, builtIn: true,
            activate: posture.activate
        )
        let offlineHost = CompanionHost(
            registrations: [offlinePosture, offlineThread],
            defaults: offlineDefaults,
            presentsOnScreen: false,
            fetchCatalog: { throw ExtensionCatalog.CatalogError.unavailable }
        )
        await offlineHost.extensions.requestCatalog()?.value
        try require(offlineHost.extensions.catalogStatus == .failed)
        try require(offlineHost.extensions.availableBuiltInEntries.map(\.id) == ["posture", "thread"])
        offlineHost.extensions.installAndEnable("thread")
        try require(offlineHost.extensions.installed["thread"] == true && offlineHost.extensions.active["thread"] != nil)
        try require(offlineHost.extensions.availableBuiltInEntries.map(\.id) == ["posture"])
        if let path = ProcessInfo.processInfo.environment["MOKUKU_V2_RENDER_DIR"] {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            offlineHost.showSettings()
            if let win = offlineHost.settingsWindow {
                win.setContentSize(NSSize(width: 780, height: 640))
                for (page, name) in [
                    (CompanionHost.SettingsPage.companion, "mokuku-companion"),
                    (.extensions, "mokuku-extensions"),
                    (.configuration("thread"), "mokuku-thread")
                ] {
                    offlineHost.settingsPage = page
                    try await Task.sleep(for: .milliseconds(120))
                    if let view = win.contentView {
                        view.layoutSubtreeIfNeeded()
                        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                            view.cacheDisplay(in: view.bounds, to: bitmap)
                            try bitmap.representation(using: .png, properties: [:])?
                                .write(to: folder.appendingPathComponent(name + ".png"))
                        }
                    }
                }
            }
            let monModel = DiagnosticModel(demo: true)
            let monDesktop = DesktopCoordinator(model: monModel)
            let monView = NSHostingView(rootView: MonitorWindowView(model: monModel, desktop: monDesktop))
            let monWin = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 780, height: 540),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            monWin.contentView = monView
            monWin.orderFront(nil)
            try await Task.sleep(for: .milliseconds(120))
            monView.layoutSubtreeIfNeeded()
            if let bitmap = monView.bitmapImageRepForCachingDisplay(in: monView.bounds) {
                monView.cacheDisplay(in: monView.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?
                    .write(to: folder.appendingPathComponent("v2-monitor.png"))
            }
            monWin.orderOut(nil)
            monDesktop.shutdown()
            monModel.shutdown()
        }
        offlineHost.shutdown()
    }

    private static func checkHUD() async throws {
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
        let file = FocusItem("Sublime Text", "/tmp/QA57/Mokuku 更新说明.txt — Sublime Text (UNREGISTERED)")
        try require(file.subject == "Mokuku 更新说明.txt")
        try require(file.matches(FocusItem("Chrome", "Mokuku 更新说明 - Google Chrome")))
        try require(!file.matches(FocusItem("TextEdit", "桌面伙伴安装指南.txt")))
        let project = FocusItem("Google Chrome", "go1f/mokuku")
        let alternate = FocusItem("Microsoft Edge", "GitHub - go1f/mokuku · GitHub")
        var browsers = FocusTrace()
        for (step, sample) in [project, alternate, FocusItem("Microsoft Edge", "Apple"), alternate].enumerated() {
            let start = Double(step * 5)
            browsers.observe(sample, at: start)
            browsers.observe(sample, at: start + 3)
            try require(browsers.items.first?.id == [0,0,1,0][step])
        }
        try require(browsers.items.first?.note == "上次停在 Microsoft Edge")
        try require(HUDRehearsal.frame(8).last?.candidate == true && HUDRehearsal.frame(24).isEmpty)
        try require(HUDRehearsal.snapshot(14).primaryReturn != nil && HUDRehearsal.snapshot(14).recent.count == 2)
        try require(HUDRehearsal.snapshot(30) == .empty)
        let screen = CGRect(x: -1440, y: 112, width: 1440, height: 873)
        let richSnap = HUDRehearsal.snapshot(14)
        for left in [true, false] {
            let orbitRect = HUDLayout.frame(in: screen, left: left)
            try require(screen.contains(orbitRect))
            try require(orbitRect.height >= screen.height * 0.88 && orbitRect.width <= screen.width * 0.58)
            let perchOpen = HUDLayout.companionPerch(phase: .open, left: left, title: "星轨概念回归", taskID: 1)
            let perchFolded = HUDLayout.companionPerch(phase: .folded, left: left, title: "星轨概念回归", taskID: 1)
            try require(perchOpen != nil && perchFolded == nil)
            // 最多 3 项并行（未来 / 当下 / 过去），文字抱在圆圈内
            let openSpecs = HUDLayout.nodeSpecs(for: richSnap, left: left)
            try require(openSpecs.count <= 3, "Max 3 parallel tasks allowed, got \(openSpecs.count)")
        }
        let samplePast = ContextTask(id: 1, title: "2026 Q4 校对上线公告与灰度排期.pdf", sourceApp: "飞书", canReturn: true)
        let msg1 = MokukuThread.pastBubbleMessage(for: samplePast, waitingSeconds: 10)
        let msg2 = MokukuThread.pastBubbleMessage(for: samplePast, waitingSeconds: 180)
        let msg3 = MokukuThread.pastBubbleMessage(for: samplePast, waitingSeconds: 360)
        try require(msg1 == "↩ 刚才\n校对上线公告", "Unexpected condensed past bubble: \(msg1)")
        try require(msg2 == "还记得吗\n校对上线公告", "Unexpected condensed past bubble: \(msg2)")
        try require(msg3 == "慢慢嚟\n校对上线公告", "Unexpected condensed past bubble: \(msg3)")
        let polishedPast = ContextTask(id: 2, title: "2026 Q4 非常长的原始窗口标题.pdf", sourceApp: "Google Chrome", canReturn: true, shortTitle: "青屿付款")
        try require(MokukuThread.pastBubbleMessage(for: polishedPast, waitingSeconds: 5) == "↩ 刚才\n青屿付款", "displayTitle should take precedence in past bubble")
        try require(HUDLayout.compactTitle("飞书云文档 - 确认海外对账单付款期限", maxUnits: 7.5).count <= 8)
        let suite = "Mokuku.Thread.Check." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let pet = DesktopPetController(defaults: defaults, presentsOnScreen: false, coveredDisplays: { [] })
        pet.setEnabled(true)
        defer { pet.shutdown() }
        let thread = MokukuThread(companion: pet, defaults: defaults, coveredDisplays: { [] }, useKeychain: false)
        try require(thread.trafficMode == .off, "Default traffic mode must be .off for zero unsolicited requests")
        thread.applyLocalMagpiePreset()
        try require(thread.modelBaseURL == "http://127.0.0.1:3425/v1" && thread.modelName == "group/bg-worker" && thread.trafficMode == .smart)
        thread.openPayloadPreview()
        try require(thread.showPayloadPreview && thread.previewPayloadText.contains("group/bg-worker") && !thread.previewPayloadText.contains("Bearer"))
        thread.showPayloadPreview = false
        thread.trafficMode = .off
        thread.start()
        try require(pet.contextMenuProvider != nil)
        try require(!thread.statusSubmenu.items.isEmpty)
        try require(thread.phase == .folded && !thread.isOrbitVisible)
        thread.toggleDemo()
        try require(thread.demo && thread.phase == .open && thread.isOrbitVisible)
        try require(thread.panel.ignoresMouseEvents && !thread.panel.canBecomeKey && !thread.panel.isKeyWindow)
        thread.foldOrbit()
        try require(thread.phase == .folded)
        thread.toggleDemo()
        // 核验语义模型端到端（可选回环 Mock 环境变量）与用户纠偏状态一致性
        if let mockURL = ProcessInfo.processInfo.environment["MOKUKU_SEMANTIC_MOCK_URL"] {
            let mockCfg = SemanticServiceConfig(baseURL: mockURL, model: "mock-v21", trafficMode: .unlimited)
            let conn = await thread.semantic.testConnection(config: mockCfg, apiKey: "")
            try require(conn.ok, "Mock semantic connection failed: \(conn.summary)")
            try require(conn.summary.contains("青屿付款"), "Unexpected mock connection summary: \(conn.summary)")

            // 端到端链路：ContextEngine 产生两项跨应用任务 → SemanticWorker 异步回环请求 → 归并并产出短标题「青屿付款」
            let liveEngine = ContextEngine(selfPID: -1, selfBundleID: "test.self")
            _ = await liveEngine.observeSignal(ContextSignal(timestamp: 0, pid: 101, appName: "DSH", windowTitle: "确认青屿付款条款", trigger: .activation))
            _ = await liveEngine.observeSignal(ContextSignal(timestamp: 3, pid: 101, appName: "DSH", windowTitle: "确认青屿付款条款", trigger: .heartbeat))
            _ = await liveEngine.observeSignal(ContextSignal(timestamp: 5, pid: 102, appName: "Google Chrome", windowTitle: "青屿合同原文.pdf", trigger: .activation))
            let beforeMerge = await liveEngine.observeSignal(ContextSignal(timestamp: 8, pid: 102, appName: "Google Chrome", windowTitle: "青屿合同原文.pdf", trigger: .heartbeat))
            try require(beforeMerge.current != nil && beforeMerge.primaryReturn != nil, "Expected two tasks before semantic merge")

            let worker = SemanticWorker()
            await worker.updateConfig(mockCfg, apiKey: "")
            let merged: (SemanticJudgment?, SemanticUsageStats) = await withCheckedContinuation { cont in
                Task {
                    await worker.submit(snapshot: beforeMerge, signal: nil) { judgment, stats in
                        cont.resume(returning: (judgment, stats))
                    }
                }
            }
            try require(merged.0?.relation == .sameAsTask && merged.0?.shortTitle == "青屿付款", "Unexpected worker submit judgment: \(String(describing: merged.0))")
            try require(merged.1.requestCount == 1 && merged.1.promptTokens == 195 && merged.1.completionTokens == 28, "Unexpected usage stats: \(merged.1)")
            let afterMerge = await liveEngine.applySemanticJudgment(merged.0!)
            try require(afterMerge.current?.displayTitle == "青屿付款" && afterMerge.primaryReturn == nil, "Cross-app merge should unify tasks under 青屿付款")
        }
        // 核验用户纠偏（刚才判断错了 → 刚才那件已经做完了）
        let corrEngine = ContextEngine(selfPID: -1, selfBundleID: "test.self")
        _ = await corrEngine.observeSignal(ContextSignal(timestamp: 0, pid: 201, appName: "飞书", windowTitle: "上线公告", trigger: .activation))
        _ = await corrEngine.observeSignal(ContextSignal(timestamp: 3, pid: 201, appName: "飞书", windowTitle: "上线公告", trigger: .heartbeat))
        _ = await corrEngine.observeSignal(ContextSignal(timestamp: 5, pid: 202, appName: "Xcode", windowTitle: "修登录跳转", trigger: .activation))
        let beforeCorr = await corrEngine.observeSignal(ContextSignal(timestamp: 8, pid: 202, appName: "Xcode", windowTitle: "修登录跳转", trigger: .heartbeat))
        try require(beforeCorr.primaryReturn != nil)
        let afterCorr = await corrEngine.applyUserCorrection(.pastCompleted, at: 9)
        try require(afterCorr.primaryReturn == nil && afterCorr.current?.title == "修登录跳转")
        if let dir = ProcessInfo.processInfo.environment["MOKUKU_THREAD_SETTINGS_RENDER"] {
            let hostView = NSHostingView(rootView: ThreadSettings(thread: thread))
            let win = NSWindow(
                contentRect: NSRect(x: -4000, y: -4000, width: 580, height: 780),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            win.contentView = hostView
            win.orderFront(nil)
            hostView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(120))
            hostView.layoutSubtreeIfNeeded()
            if let bitmap = hostView.bitmapImageRepForCachingDisplay(in: hostView.bounds) {
                hostView.cacheDisplay(in: hostView.bounds, to: bitmap)
                try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir))
            }
            win.orderOut(nil)
        }
        thread.stop()
        try require(!thread.panel.isVisible)
        try require(pet.contextMenuProvider == nil)
        if let path = ProcessInfo.processInfo.environment["MOKUKU_THREAD_RENDER"] {
            let demoSnap = HUDRehearsal.snapshot(14)
            let preview = HUDOrbitView(
                snapshot: demoSnap,
                left: false,
                demo: true,
                animateStars: false
            )
            try NativeViewRender.png(preview, size: HUDLayout.baseSize, to: URL(fileURLWithPath: path))
            let pair = HStack(spacing: 16) {
                preview
                    .frame(width: HUDLayout.baseSize.width, height: HUDLayout.baseSize.height)
                    .padding(16)
                    .background(Color.white)
                preview
                    .frame(width: HUDLayout.baseSize.width, height: HUDLayout.baseSize.height)
                    .padding(16)
                    .background(Color(red: 0.11, green: 0.115, blue: 0.13))
            }
            try NativeViewRender.png(pair, size: CGSize(width: (HUDLayout.baseSize.width + 32) * 2 + 16, height: HUDLayout.baseSize.height + 32), to: URL(fileURLWithPath: path + ".pair.png"))
        }
    }
}
