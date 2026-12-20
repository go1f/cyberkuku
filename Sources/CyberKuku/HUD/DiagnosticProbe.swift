import AppKit
import ApplicationServices
import Foundation

struct ProbeSample: Sendable {
    var title = ""
    var role = ""
    var section = ""
    var window = ""
    var status = ""
    var edited = false
    var editKnown = false
    var titleStatus = ""
}

actor DiagnosticProbe {
    private var windows: [(pid_t, AXUIElement, String)] = []

    private var nextWindow = 1

    func reset() {
        windows.removeAll()
        nextWindow = 1
    }

    func read(pid: pid_t, allowTitles: Bool) -> ProbeSample {
        var sample = ProbeSample()
        guard allowTitles else {
            sample.status = "disabled"
            return sample
        }
        guard AXIsProcessTrusted() else {
            sample.status = "noPermission"
            return sample
        }
        guard pid > 0 else {
            sample.status = "unsupported"
            return sample
        }
        // 密码管理器的面板标题也可能包含账户信息。
        let identity = NSRunningApplication(processIdentifier: pid)
        let appIdentity = "\(identity?.bundleIdentifier ?? "") \(identity?.localizedName ?? "")".lowercased()
        if ["1password", "com.apple.passwords", "bitwarden", "keychain", "keepass", "密码管理", "钥匙串"].contains(where: { appIdentity.contains($0) }) {
            sample.status = "sensitive"
            return sample
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        var rawWindow: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &rawWindow)
        guard result == .success, let rawWindow, CFGetTypeID(rawWindow) == AXUIElementGetTypeID() else {
            sample.status = result == .cannotComplete ? "timeout" : "unsupported"
            return sample
        }
        let window = rawWindow as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.08)
        if let index = windows.firstIndex(where: { $0.0 == pid && CFEqual($0.1, window) }) {
            let existing = windows.remove(at: index)
            windows.append(existing)
            sample.window = existing.2
        } else {
            sample.window = "W\(nextWindow)"
            nextWindow += 1
            if windows.count >= 128 { windows.removeFirst() }
            windows.append((pid, window, sample.window))
        }
        var rawFocus: CFTypeRef?
        let focusResult = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &rawFocus)
        let focus: AXUIElement? = rawFocus.flatMap {
            CFGetTypeID($0) == AXUIElementGetTypeID() ? ($0 as! AXUIElement) : nil
        }
        if let focus {
            AXUIElementSetMessagingTimeout(focus, 0.08)
            sample.role = string(focus, kAXRoleAttribute)
        }
        let edit = boolResult(window, "AXEdited")
        sample.edited = edit ?? false
        sample.editKnown = edit != nil
        sample.status = focusResult == .cannotComplete ? "timeout" : "ok"
        let titleRead = stringResult(window, kAXTitleAttribute)
        let title = titleRead.0
        sample.titleStatus = titleRead.1
        let sensitiveWords = ["password", "passcode", "credential", "密码", "口令", "验证码", "1password", "bitwarden", "keychain", "钥匙串", "密码管理", "private browsing", "incognito", "inprivate", "无痕浏览", "隐私浏览"]
        func sensitive(_ text: String) -> Bool {
            let lower = text.lowercased()
            return sensitiveWords.contains { lower.contains($0) }
        }
        if sample.role == "AXSecureTextField" ||
            (focus.map { string($0, kAXSubroleAttribute) == "AXSecureTextField" } ?? false) || sensitive(title) {
            sample.status = "sensitive"
            return sample
        }
        if let focus {
            // 只取限定的控件标签，不读取输入框的值。
            let labelRoles: Set<String> = ["AXButton", "AXRadioButton", "AXCheckBox", "AXTab", "AXMenuItem", "AXRow"]
            if labelRoles.contains(sample.role) {
                sample.section = string(focus, kAXTitleAttribute)
            }
            // 邻近标签组或侧栏只读取一个选中项。
            if sample.section.isEmpty, let parent = element(focus, kAXParentAttribute) {
                AXUIElementSetMessagingTimeout(parent, 0.08)
                let parentRole = string(parent, kAXRoleAttribute)
                if ["AXTabGroup", "AXOutline", "AXList"].contains(parentRole) {
                    var selected: CFArray?
                    if AXUIElementCopyAttributeValues(parent, kAXSelectedChildrenAttribute as CFString, 0, 1, &selected) == .success,
                       let item = (selected as? [AnyObject])?.first, CFGetTypeID(item) == AXUIElementGetTypeID() {
                        let selectedElement = item as! AXUIElement
                        AXUIElementSetMessagingTimeout(selectedElement, 0.08)
                        let role = string(selectedElement, kAXRoleAttribute)
                        if labelRoles.contains(role) {
                            sample.section = string(selectedElement, kAXTitleAttribute)
                        }
                    }
                }
            }
            if sensitive(sample.section) {
                sample.section = ""
                sample.status = "sensitive"
                return sample
            }
        }
        // 异步读取期间窗口可能切换，不能把旧窗口内容归到当前窗口。
        var current: CFTypeRef?
        let check = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &current)
        guard check == .success, let current,
              CFGetTypeID(current) == AXUIElementGetTypeID(), CFEqual(window, current) else {
            return ProbeSample(status: "focusChanged")
        }
        sample.title = title
        return sample
    }

    private func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let text = value as? String else { return "" }
        return String(text.prefix(256))
    }

    private func stringResult(_ element: AXUIElement, _ attribute: String) -> (String, String) {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success else { return ("", result == .cannotComplete ? "timeout" : "unsupported") }
        guard let text = value as? String else { return ("", "unsupported") }
        let trimmed = String(text.prefix(256))
        return (trimmed, trimmed.isEmpty ? "empty" : "ok")
    }

    private func boolResult(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? Bool
    }
}
