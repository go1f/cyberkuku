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
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sample()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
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
        let origin = HUDLayout.origin(in: area, left: left)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }

    func toggleDemo() {
        demo.toggle()
        demoStart = demo ? ProcessInfo.processInfo.systemUptime : nil
        if demo { display(HUDRehearsal.frame(0), opacity: 1) }
        else { display(trace.items, opacity: 1) }
    }

    private func sample() async {
        let now = ProcessInfo.processInfo.systemUptime
        if let demoStart {
            let frame = HUDRehearsal.frame(now - demoStart)
            if !frame.isEmpty { display(frame, opacity: 1); return }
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
            trace.observe(FocusItem(name, title), at: now)
        } else {
            trace.observe(nil, at: now)
        }
        display(trace.items, opacity: idle > 50 || now - trace.started > 90 ? 0.52 : 1)
    }

    private func display(_ items: [FocusItem], opacity: CGFloat) {
        guard !items.isEmpty else { panel.orderOut(nil); return }
        if view.rootView.items != items || view.rootView.demo != demo {
            view.rootView = HUDView(items: items, demo: demo, left: left)
        }
        place()
        if panel.alphaValue != opacity {
            NSAnimationContext.runAnimationGroup {
                $0.duration = 0.45
                panel.animator().alphaValue = opacity
            }
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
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
                Toggle("显示窗口标题", isOn: $hud.titles)
                if hud.titles && !hud.trusted {
                    Button("打开辅助功能设置…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }
                Text("默认只显示应用名。窗口标题需辅助功能授权，可能包含私人信息。切换记录仅留在内存中，停用插件即清空。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("场景演示") {
                Button(hud.demo ? "结束演示" : "播放 24 秒演示") { hud.toggleDemo() }
                Text("从 DSH 评审切到飞书会议，再回到 Agent 的比对结果。使用模拟数据，结束后自动恢复实时显示。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
