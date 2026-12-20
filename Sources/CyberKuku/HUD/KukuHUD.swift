import AppKit
import SwiftUI
import ApplicationServices

@MainActor
final class KukuHUD: ObservableObject {
    static var registration: ExtensionRegistration {
        ExtensionRegistration(id: "kuku-hud", title: "Kuku-HUD",
            detail: "在桌面侧边保留切换前的工作线索。仅在本机临时显示。",
            symbol: "puzzlepiece.extension") { context in
                let hud = KukuHUD(companion: context.companion)
                hud.start()
                return ActiveExtension(configuration: { AnyView(HUDSettings(hud: hud)) }, stop: { hud.stop() })
            }
    }

    let diagnostics = HUDDiagnostics()
    private weak var companion: CompanionStage?
    private var interruptionEnd: Task<Void, Never>?
    private var lastEmphasis = -Double.infinity
    private var pendingItems: [OrbitTask] = []
    private var pendingPhase: OrbitPhase = .quiet
    private var yielded = false
    private var demoBeat = false
    private(set) var message: String?

    init(companion: CompanionStage? = nil) {
        self.companion = companion
    }

    private var pointerLoop: Task<Void, Never>?
    private var faded = false
    private var revealPointer: CGPoint?
    private let reader = WindowReader()
    private var trace = FocusTrace()
    private var demoStart: Double?
    private var loop: Task<Void, Never>?
    private let view = NSHostingView(rootView: HUDView(items: [], phase: .quiet))
    let panel = NSPanel(contentRect: NSRect(origin: .zero, size: HUDLayout.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    @Published private(set) var demo = false
    @Published private(set) var trusted = false
    @Published var titles = UserDefaults.standard.bool(forKey: "hud.titles") {
        didSet {
            diagnostics.stop()
            UserDefaults.standard.set(titles, forKey: "hud.titles")
            clear()
        }
    }
    @Published var left = UserDefaults.standard.bool(forKey: "hud.left") {
        didSet {
            UserDefaults.standard.set(left, forKey: "hud.left")
            render()
        }
    }

    private let hit = NSPanel(contentRect:.zero, styleMask:[.borderless,.nonactivatingPanel], backing:.buffered, defer:false)
    private var restoring: Task<Void,Never>?
    private var revision = 0

    @objc private func resumePrevious() {
        guard hit.isVisible, let target = pendingItems.last, target.canReturn, restoring == nil else { return }
        if demo {
            demoStart = ProcessInfo.processInfo.systemUptime - 17
            display(HUDRehearsal.frame(17),phase:.open)
            return
        }
        revision += 1
        let operation = revision
        diagnostics.event("restore", status:"requested", operation:operation, target:target.id)
        restoring = Task { [weak self, reader] in
            let success = await reader.restore(id:target.id)
            guard let self, !Task.isCancelled else { return }
            self.diagnostics.event("restore",status:success ? "verified" : "failed", operation:operation, target:target.id)
            self.restoring = nil
            if success { self.trace.resume(target.id, at:ProcessInfo.processInfo.systemUptime) }
            else { self.trace.discard(target.id) }
            self.display(self.trace.items,phase:.open)
        }
    }

    func start() {
        hit.backgroundColor = NSColor.black.withAlphaComponent(0.005)
        hit.isOpaque = false
        hit.hasShadow = false
        hit.hidesOnDeactivate = false
        hit.level = .floating
        hit.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        let button = NSButton(title:"",target:self,action:#selector(resumePrevious))
        button.setAccessibilityLabel("切回上一项任务")
        button.isBordered = false
        hit.contentView = button
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.sharingType = .none
        panel.contentView = view
        companion?.onReminderChanged = { [weak self] in self?.remindersChanged($0) }
        companion?.onHUDInterrupted = { [weak self] in
            guard let self else { return }
            self.yielded = true
            self.endInterruption()
        }
        pointerLoop = Task { [weak self] in
            while !Task.isCancelled {
                self?.avoidPointer()
                try? await Task.sleep(for: .milliseconds(self?.panel.isVisible == true ? 100 : 500))
            }
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sample()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        diagnostics.stop()
        companion?.onReminderChanged = { _ in }
        companion?.onHUDInterrupted = {}
        pointerLoop?.cancel()
        pointerLoop = nil
        loop?.cancel()
        loop = nil
        clear()
        panel.contentView = nil
    }

    private func clear() {
        revision += 1
        restoring?.cancel()
        restoring = nil
        Task { [reader] in await reader.reset() }
        trace = FocusTrace()
        hide()
    }

    private func hide() {
        interruptionEnd?.cancel()
        interruptionEnd = nil
        message = nil
        pendingItems = []
        companion?.setHUDBubbleSuppressed(false)
        companion?.followHUD(center: nil, left: left, emphasis: false, scale: 1)
        hit.orderOut(nil)
        panel.orderOut(nil)
        faded = false
        panel.alphaValue = 1
        if !view.rootView.items.isEmpty || view.rootView.interruption != nil {
            view.rootView = HUDView(items: [], phase: .quiet)
        }
    }

    private func place() {
        guard let area = NSScreen.screens.first?.visibleFrame else { return }
        let frame = HUDLayout.frame(in: area, left: left)
        if view.rootView.canvas != frame.size { view.rootView.canvas = frame.size }
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    func toggleDemo() {
        revision += 1
        restoring?.cancel()
        restoring = nil
        demo.toggle()
        demoBeat = false
        yielded = false
        demoStart = demo ? ProcessInfo.processInfo.systemUptime : nil
        if demo { display(HUDRehearsal.frame(0), phase: .open) }
        else { display(trace.items, phase: .quiet) }
    }

    private func sample() async {
        let now = ProcessInfo.processInfo.systemUptime
        guard restoring == nil else { return }
        let generation = revision
        if let demoStart {
            let frame = HUDRehearsal.frame(now - demoStart)
            if !frame.isEmpty {
                let t = now - demoStart

                demoBeat = (20..<22).contains(t)
                display(frame, phase: t < 23 ? .open : .quiet)
                return
            }
            toggleDemo()
            return
        }
        let idle = [CGEventType.mouseMoved, .keyDown, .scrollWheel, .leftMouseDown, .leftMouseDragged, .rightMouseDown]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
        if idle >= 120 {
            if panel.isVisible { hide() }
            trace.observe(nil, at: now)
            if idle >= 600 && trace.current != nil { clear() }
            return
        }
        let permission = titles && AXIsProcessTrusted()
        if trusted != permission {
            trusted = permission
            if !permission { clear() }
        }
        let front = NSWorkspace.shared.frontmostApplication
        if let front, front.activationPolicy == .regular, front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
           let name = front.localizedName {
            let pid = front.processIdentifier
            let title = permission ? await reader.title(of: pid) : ""
            guard generation == revision, !Task.isCancelled, !demo, permission == trusted, (!permission || titles),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            let item = FocusItem(name, title)
            if titles && (!permission || item.subject.isEmpty) {
                trace.observe(nil, at: now)
            } else {
                trace.observe(item, at: now)
                if trace.current == item, let active = trace.items.first {
                    await reader.remember(id:active.id,pid:pid,title:title)
                    guard generation == revision, !Task.isCancelled else { return }
                }
            }
        } else {
            trace.observe(nil, at: now)
        }
        let age = now - trace.started
        if trace.candidate == nil && age >= 8 && message == nil && !panel.isVisible { return }
        display(trace.items, phase: trace.candidate != nil || age < 8 ? .open : .quiet)
    }

    private func avoidPointer() {
        guard panel.isVisible else { return }
        let width: CGFloat
        switch view.rootView.phase {
        case .open: width = HUDLayout.size.width
        case .edge: width = 275
        case .quiet: width = 40
        }
        var zone = panel.frame
        let scaledWidth = width * zone.width / HUDLayout.size.width
        if !left { zone.origin.x = zone.maxX - scaledWidth }
        zone.size.width = scaledWidth
        let pad: CGFloat = faded ? -14 : 0
        let pointer = NSEvent.mouseLocation
        // A cursor parked on this half of the screen should not hide the
        // entire reveal. Yield as soon as the person actually moves here.
        if let start = revealPointer {
            if hypot(start.x - pointer.x, start.y - pointer.y) < 3 { return }
            revealPointer = nil
        }
        let onButton = hit.isVisible && hit.frame.insetBy(dx:-12,dy:-12).contains(pointer)
        let inside = !onButton && zone.insetBy(dx: pad, dy: pad).contains(pointer)
        guard inside != faded else { return }
        faded = inside
        if message != nil { companion?.setHUDBubbleSuppressed(!inside) }
        NSAnimationContext.runAnimationGroup {
            $0.duration = inside ? 0.08 : 0.32
            panel.animator().alphaValue = inside ? (hit.isVisible ? 0.22 : 0.025) : 1
        }
    }

    private func remindersChanged(_ messages: [String]) {
        if let message {
            if !messages.contains(message) { endInterruption() }
            return
        }
        // Each alert episode gets a brief entrance. Recovery jitter or a second
        // alert must never keep the large panel over someone's work.
        let now = ProcessInfo.processInfo.systemUptime
        guard let first = messages.first, !yielded, !faded, now-lastEmphasis >= 20 else { return }
        message = first
        render()
        guard message != nil else { return }
        lastEmphasis = now
        interruptionEnd = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.8))
            if !Task.isCancelled { self?.endInterruption() }
        }
    }

    private func endInterruption() {
        interruptionEnd?.cancel()
        interruptionEnd = nil
        message = nil
        demoBeat = false
        companion?.setHUDBubbleSuppressed(false)
        render()
    }

    private func display(_ items: [OrbitTask], phase: OrbitPhase) {
        if pendingItems.first?.id != items.first?.id { yielded = false }
        pendingItems = items
        pendingPhase = phase
        render()
    }

    private func positionCompanion(_ phase: OrbitPhase, speaking: Bool) -> Bool {
        guard !yielded, let companion else { return false }
        let perch = CompanionPerch(phase: phase, left: left, speaking: speaking, task: pendingItems.first?.id ?? 0)
        let frame = panel.frame
        let factor = perch.scale * frame.height / HUDLayout.size.height
        return companion.followHUD(center: perch.position(in: frame), left: left,
                                   emphasis: speaking, scale: factor)
    }

    private func render() {
        guard (!pendingItems.isEmpty && pendingPhase != .quiet) || message != nil else { hide(); return }
        place()
        var line = message
        if demoBeat && companion?.visibleReminderMessages.isEmpty == true { line = "双肩放平" }
        var phase = line == nil ? pendingPhase : .open
        let perched = positionCompanion(phase, speaking: line != nil)
        if !perched && line != nil {
            interruptionEnd?.cancel()
            interruptionEnd = nil
            line = nil
            message = nil
            phase = pendingPhase
            if pendingItems.isEmpty { hide(); return }
        }
        companion?.setHUDBubbleSuppressed(message != nil && !faded)
        let current = view.rootView
        if line == nil, current.interruption == nil, current.perched, perched,
           current.demo == demo, let active = pendingItems.first, current.items.first?.id != active.id {
            companion?.hopHUD(returning:active.resumed)
        }
        if line == nil && pendingItems.last?.canReturn == true {
            let s = panel.frame.height/480
            hit.setFrame(CGRect(x:panel.frame.minX+16*s,y:panel.frame.maxY-329*s,width:93*s,height:32*s),display:true)
            if !hit.isVisible { hit.orderFrontRegardless() }
        } else { hit.orderOut(nil) }
        if !faded && (phase == .open && current.phase != .open || line != nil && current.interruption == nil) {
            revealPointer = NSEvent.mouseLocation
        }
        if current.items != pendingItems || current.demo != demo || current.phase != phase ||
           current.left != left || current.interruption != line || current.perched != perched {
            view.rootView = HUDView(items: pendingItems, demo: demo, left: left, phase: phase,
                                    canvas: current.canvas, interruption: line, perched: perched)
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        avoidPointer()
    }
}

private struct HUDSettings: View {
    @ObservedObject var hud: KukuHUD
    var body: some View {
        SettingsForm {
            Section("桌面浮层") {
                Picker("位置", selection: $hud.left) {
                    Text("左侧中部").tag(true)
                    Text("右侧中部").tag(false)
                }
                Toggle("按窗口标题识别跨应用任务", isOn: $hud.titles)
                if hud.titles && !hud.trusted {
                    Button("打开辅助功能设置…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
                Text("关闭时仅区分应用。开启后按相似标题、相同文档或工单号归并。窗口标题需辅助功能授权，可能包含私人信息。日常记录仅留在内存中。手动开启诊断才会保存本机日志。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HUDDiagnosticSection(session:hud.diagnostics, titles:hud.titles)
            Section("场景演示") {
                Button(hud.demo ? "结束演示" : "播放 24 秒演示") { hud.toggleDemo() }
                Text("体验任务切换、小灰猫插话和回到原任务的过程。使用模拟数据，结束后自动恢复实时显示。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
