import AppKit
import ApplicationServices

/// AX requests can block on another process. Keep both the requests and their
/// short-lived window references off the UI thread.
actor WindowReader {
    private struct Window {
        let element: AXUIElement
        let title: String
    }

    private struct Target {
        let id: Int
        let app: NSRunningApplication
        let window: Window?
    }

    private var sample: Window?
    private var targets: [Target] = []

    private func focusedWindow(of pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.2)
        return window
    }

    private func title(of window: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    func title(of pid: pid_t) -> String {
        sample = nil
        guard let window = focusedWindow(of: pid), let title = title(of: window), !title.isEmpty else { return "" }
        sample = Window(element: window, title: title)
        return title
    }

    /// Only commit an observation once FocusTrace has accepted it. In app-only
    /// mode there is deliberately no accessibility lookup, even on return.
    func remember(id: Int, pid: pid_t, title: String) {
        defer { sample = nil }
        targets.removeAll { $0.id == id }
        guard pid > 0, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return }
        let window: Window?
        if title.isEmpty {
            window = nil
        } else {
            var owner: pid_t = 0
            guard let sample, sample.title == title,
                  AXUIElementGetPid(sample.element, &owner) == .success, owner == pid else { return }
            window = sample
        }
        store(Target(id: id, app: app, window: window))
    }

    private func store(_ target: Target) {
        targets.insert(target, at: 0)
        if targets.count > 12 { targets.removeLast() }
    }

    func reset() {
        sample = nil
        targets.removeAll()
    }

    func restore(id: Int) async -> Bool {
        guard !Task.isCancelled, let target = targets.first(where: { $0.id == id }) else { return false }
        let app = target.app
        let pid = app.processIdentifier
        guard !app.isTerminated, NSRunningApplication(processIdentifier: pid) == app else { return false }
        if let window = target.window {
            // A browser can keep the same window while changing its active tab.
            // Never activate a different document, even if the app still exists.
            let element = window.element
            guard AXIsProcessTrusted(), title(of: element) == window.title else { return false }
            var minimized: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minimized) == .success,
               minimized as? Bool == true,
               AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) != .success {
                return false
            }
            guard !Task.isCancelled else { return false }
            let raised = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            let main = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
            guard raised == .success || main == .success || focusedWindow(of: pid) == element else { return false }
        }
        guard !Task.isCancelled, app.isActive || app.activate(options: []) else { return false }
        // Activation is asynchronous. Only report success when the right
        // application and, if available, the original window really have focus.
        for attempt in 0...5 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(60)) }
            guard !Task.isCancelled, !app.isTerminated, targets.contains(where: { $0.id == id && $0.app == app })
            else { return false }
            guard app.isActive else { continue }
            guard let window = target.window else { return true }
            if focusedWindow(of: pid) == window.element { return title(of: window.element) == window.title }
        }
        return false
    }

    static func check() async -> Bool {
        await WindowReader().checkInvalidation()
    }

    private func checkInvalidation() async -> Bool {
        // Never activate a real app during checks.
        let app = NSRunningApplication.current
        store(Target(id: 0, app: app, window: nil))
        remember(id: 0, pid: app.processIdentifier, title: "No matching window sample")
        guard targets.isEmpty, await restore(id: 0) == false else { return false }
        for id in 0...12 { store(Target(id: id, app: app, window: nil)) }
        guard targets.count == 12, targets.last?.id == 1 else { return false }
        reset()
        guard targets.isEmpty, sample == nil else { return false }
        return await restore(id: 12) == false
    }
}
