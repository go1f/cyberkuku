import AppKit
import ApplicationServices

enum RestoreFailure: String, Equatable, Sendable {
    case missingTarget
    case appTerminated
    case tabOrTitleChanged
    case windowClosed
    case noPermission
    case activationFailed
    case cancelled

    var briefMessage: String {
        switch self {
        case .missingTarget: return "未记录原窗口位置"
        case .appTerminated: return "原应用已退出"
        case .tabOrTitleChanged: return "原标签或内容已变更"
        case .windowClosed: return "原窗口已关闭"
        case .noPermission: return "需要辅助功能权限以核验原窗口"
        case .activationFailed: return "未能切回原窗口"
        case .cancelled: return "已取消切回"
        }
    }
}

struct RestoreOutcome: Equatable, Sendable {
    let succeeded: Bool
    let failure: RestoreFailure?
    let canFallbackToApp: Bool
    let appName: String

    static let ok = RestoreOutcome(succeeded: true, failure: nil, canFallbackToApp: false, appName: "")
}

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

    /// Only commit an observation once ContextEngine/FocusTrace has accepted it. In app-only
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

    func restoreOutcome(id: Int, allowAppFallback: Bool = false) async -> RestoreOutcome {
        if Task.isCancelled {
            return RestoreOutcome(succeeded: false, failure: .cancelled, canFallbackToApp: false, appName: "")
        }
        guard let target = targets.first(where: { $0.id == id }) else {
            return RestoreOutcome(succeeded: false, failure: .missingTarget, canFallbackToApp: false, appName: "")
        }
        let app = target.app
        let pid = app.processIdentifier
        let appName = app.localizedName ?? ""
        guard !app.isTerminated, NSRunningApplication(processIdentifier: pid) == app else {
            return RestoreOutcome(succeeded: false, failure: .appTerminated, canFallbackToApp: false, appName: appName)
        }

        let verifyWindow = allowAppFallback ? nil : target.window
        if let window = verifyWindow {
            // A browser can keep the same window while changing its active tab.
            // Never activate a different document unless the user explicitly chooses app fallback.
            guard AXIsProcessTrusted() else {
                return RestoreOutcome(succeeded: false, failure: .noPermission, canFallbackToApp: true, appName: appName)
            }
            let element = window.element
            guard let currentTitle = title(of: element) else {
                return RestoreOutcome(succeeded: false, failure: .windowClosed, canFallbackToApp: true, appName: appName)
            }
            guard currentTitle == window.title else {
                return RestoreOutcome(succeeded: false, failure: .tabOrTitleChanged, canFallbackToApp: true, appName: appName)
            }
            var minimized: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minimized) == .success,
               minimized as? Bool == true,
               AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) != .success {
                return RestoreOutcome(succeeded: false, failure: .windowClosed, canFallbackToApp: true, appName: appName)
            }
            if Task.isCancelled {
                return RestoreOutcome(succeeded: false, failure: .cancelled, canFallbackToApp: false, appName: appName)
            }
            let raised = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            let main = AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
            guard raised == .success || main == .success || focusedWindow(of: pid) == element else {
                return RestoreOutcome(succeeded: false, failure: .windowClosed, canFallbackToApp: true, appName: appName)
            }
        }

        if Task.isCancelled {
            return RestoreOutcome(succeeded: false, failure: .cancelled, canFallbackToApp: false, appName: appName)
        }
        guard app.isActive || app.activate(options: []) else {
            return RestoreOutcome(
                succeeded: false,
                failure: .activationFailed,
                canFallbackToApp: verifyWindow != nil,
                appName: appName
            )
        }

        // Activation is asynchronous. Only report success when the right
        // application and, if available, the original window really have focus.
        for attempt in 0...5 {
            if attempt > 0 { try? await Task.sleep(for: .milliseconds(60)) }
            if Task.isCancelled {
                return RestoreOutcome(succeeded: false, failure: .cancelled, canFallbackToApp: false, appName: appName)
            }
            guard !app.isTerminated, NSRunningApplication(processIdentifier: pid) == app else {
                return RestoreOutcome(succeeded: false, failure: .appTerminated, canFallbackToApp: false, appName: appName)
            }
            guard targets.contains(where: { $0.id == id && $0.app == app }) else {
                return RestoreOutcome(succeeded: false, failure: .missingTarget, canFallbackToApp: false, appName: appName)
            }
            guard app.isActive else { continue }
            guard let window = verifyWindow else { return .ok }
            if focusedWindow(of: pid) == window.element && title(of: window.element) == window.title {
                return .ok
            }
        }

        return RestoreOutcome(
            succeeded: false,
            failure: .activationFailed,
            canFallbackToApp: verifyWindow != nil,
            appName: appName
        )
    }

    func restore(id: Int) async -> Bool {
        await restoreOutcome(id: id, allowAppFallback: false).succeeded
    }

    static func check() async -> Bool {
        await WindowReader().checkInvalidation()
    }

    private func checkInvalidation() async -> Bool {
        // Never activate a real app during checks.
        let app = NSRunningApplication.current
        store(Target(id: 0, app: app, window: nil))
        remember(id: 0, pid: app.processIdentifier, title: "No matching window sample")
        guard targets.isEmpty else { return false }

        let missing = await restoreOutcome(id: 0)
        guard !missing.succeeded, missing.failure == .missingTarget, !missing.canFallbackToApp else { return false }
        guard await restore(id: 0) == false else { return false }

        let cancelledTask = Task { () -> RestoreOutcome in
            withUnsafeCurrentTask { $0?.cancel() }
            return await self.restoreOutcome(id: 0)
        }
        let cancelled = await cancelledTask.value
        guard !cancelled.succeeded, cancelled.failure == .cancelled, !cancelled.canFallbackToApp else { return false }

        if app.isTerminated || NSRunningApplication(processIdentifier: app.processIdentifier) != app {
            store(Target(id: 98, app: app, window: nil))
            let terminated = await restoreOutcome(id: 98, allowAppFallback: false)
            guard !terminated.succeeded, terminated.failure == .appTerminated, !terminated.canFallbackToApp else {
                return false
            }
        }

        // A bogus AXUIElement fails during AX verification before app activation.
        let liveApp: NSRunningApplication?
        if !app.isTerminated && NSRunningApplication(processIdentifier: app.processIdentifier) == app {
            liveApp = app
        } else {
            liveApp = NSWorkspace.shared.runningApplications.first {
                !$0.isTerminated && $0.processIdentifier > 0 && NSRunningApplication(processIdentifier: $0.processIdentifier) == $0
            }
        }
        if let liveApp {
            let staleElement = AXUIElementCreateApplication(pid_t.max)
            store(Target(id: 99, app: liveApp, window: Window(element: staleElement, title: "Closed Window")))
            let stale = await restoreOutcome(id: 99, allowAppFallback: false)
            let expectedStaleFailure: RestoreFailure = AXIsProcessTrusted() ? .windowClosed : .noPermission
            guard !stale.succeeded, stale.failure == expectedStaleFailure, stale.canFallbackToApp else { return false }
        }

        reset()
        for id in 0...12 { store(Target(id: id, app: app, window: nil)) }
        guard targets.count == 12, targets.last?.id == 1 else { return false }
        reset()
        guard targets.isEmpty, sample == nil else { return false }

        let afterReset = await restoreOutcome(id: 12)
        guard !afterReset.succeeded, afterReset.failure == .missingTarget else { return false }
        return true
    }
}
