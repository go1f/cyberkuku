import AppKit
import SwiftUI
import ApplicationServices

private actor WindowReader {
    func title(of pid: pid_t) -> String {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return "" }
        let window = value as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.2)
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success else { return "" }
        return title as? String ?? ""
    }
}

@MainActor
final class KukuHUD: ObservableObject {
    static var registration: ExtensionRegistration {
        ExtensionRegistration(id: "kuku-hud", title: "Kuku-HUD",
            detail: "在桌面侧边保留切换前的工作线索。仅在本机临时显示。",
            symbol: "puzzlepiece.extension") { _ in
                let hud = KukuHUD()
                hud.start()
                return ActiveExtension(configuration: { AnyView(HUDSettings(hud: hud)) }, stop: { hud.stop() })
            }
    }

    private var pointerLoop: Task<Void, Never>?
    private var faded = false
    private let reader = WindowReader()
    private var trace = FocusTrace()
    private var demoStart: Double?
    private var loop: Task<Void, Never>?
    private let view = NSHostingView(rootView: HUDView(items: []))
    let panel = NSPanel(contentRect: NSRect(origin: .zero, size: HUDLayout.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    @Published private(set) var demo = false
    @Published private(set) var trusted = false
    @Published var titles = UserDefaults.standard.bool(forKey: "hud.titles") {
        didSet {
            UserDefaults.standard.set(titles, forKey: "hud.titles")
            clear()
        }
    }
    @Published var left = UserDefaults.standard.bool(forKey: "hud.left") {
        didSet {
            UserDefaults.standard.set(left, forKey: "hud.left")
            view.rootView.left = left
            place()
        }
    }

    func start() {
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.sharingType = .none
        panel.contentView = view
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
        pointerLoop?.cancel()
        pointerLoop = nil
        loop?.cancel()
        loop = nil
        clear()
        panel.contentView = nil
    }

    private func clear() {
        trace = FocusTrace()
        panel.orderOut(nil)
        view.rootView = HUDView(items: [])
    }

    private func place() {
        guard let area = NSScreen.screens.first?.visibleFrame else { return }
        let frame = HUDLayout.frame(in: area, left: left)
        if view.rootView.canvas != frame.size { view.rootView.canvas = frame.size }
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    func toggleDemo() {
        demo.toggle()
        demoStart = demo ? ProcessInfo.processInfo.systemUptime : nil
        if demo { display(HUDRehearsal.frame(0), phase: .open) }
        else { display(trace.items, phase: .quiet) }
    }

    private func sample() async {
        let now = ProcessInfo.processInfo.systemUptime
        if let demoStart {
            let frame = HUDRehearsal.frame(now - demoStart)
            if !frame.isEmpty {
                let t = now - demoStart
                let age = t < 6 ? t : t < 9 ? 0 : t < 18 ? t - 9 : t - 18
                display(frame, phase: age < 3 ? .open : age < 6 ? .edge : .quiet)
                return
            }
            toggleDemo()
        }
        let idle = [CGEventType.mouseMoved, .keyDown, .scrollWheel, .leftMouseDown, .leftMouseDragged, .rightMouseDown]
            .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
        if idle >= 120 {
            if panel.isVisible { panel.orderOut(nil) }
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
            guard !Task.isCancelled, !demo, permission == trusted, (!permission || titles),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            let item = FocusItem(name, title)
            if titles && (!permission || item.subject.isEmpty) {
                trace.observe(nil, at: now)
            } else {
                trace.observe(item, at: now)
            }
        } else {
            trace.observe(nil, at: now)
        }
        let age = now - trace.started
        display(trace.items, phase: trace.candidate != nil ? .open : age < 5 ? .open : age < 8 ? .edge : .quiet)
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
        let inside = zone.insetBy(dx: pad, dy: pad).contains(NSEvent.mouseLocation)
        guard inside != faded else { return }
        faded = inside
        NSAnimationContext.runAnimationGroup {
            $0.duration = inside ? 0.08 : 0.32
            panel.animator().alphaValue = inside ? 0.025 : 1
        }
    }

    private func display(_ items: [OrbitTask], phase: OrbitPhase) {
        guard !items.isEmpty else { panel.orderOut(nil); return }
        if view.rootView.items != items || view.rootView.demo != demo || view.rootView.phase != phase {
            view.rootView = HUDView(items: items, demo: demo, left: left, phase: phase, canvas: view.rootView.canvas)
        }
        place()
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
                Text("关闭时仅区分应用。开启后按相似标题、相同文档或工单号归并。窗口标题需辅助功能授权，可能包含私人信息。切换记录仅留在内存中，停用插件即清空。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("场景演示") {
                Button(hud.demo ? "结束演示" : "播放 24 秒演示") { hud.toggleDemo() }
                Text("从确认付款期限切到准备演示，再回来回复采购。使用模拟数据，结束后自动恢复实时显示。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
