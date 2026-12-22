import Foundation

/// 只参与诊断。最近访问过的位置与有未完成证据的位置分开呈现。
struct HUDVerdict: Codable, Equatable, Sendable {
    var task = ""
    var place = ""
    var returnTask = ""
    var returnPlace = ""
    var reason = ""
    var baselineTask = ""
    var baselineReturn = ""
    var returnEvidence: String?
}

struct DiagnosticEngine {
    private struct Entry {
        var key: String
        var name: String
        var anchor: FocusItem
        var place: String
        var workPlace: String
        var workWindow = ""
    }
    private var history: [Entry] = []
    // 被打断的工作按进入顺序恢复。已退栈的位置仍可在近期记录中再次找到。
    private var interrupted = [String]()
    private var pendingKey = ""
    private var pendingSince = 0
    private var lastMS: Int?
    private var baseline = FocusTrace()
    private var verdict = HUDVerdict()

    mutating func consume(_ input: HUDObservation) -> HUDVerdict {
        if input.kind == "gap" {
            self = DiagnosticEngine()
            return verdict
        }
        guard input.kind == "sample" else {
            if input.kind == "ignored" || input.kind == "activation" {
                pendingKey = ""
                baseline.observe(nil, at: Double(input.ms) / 1000)
            }
            return verdict
        }
        guard input.status == "ok" || input.status == "disabled" || input.status == "noPermission" else {
            pendingKey = ""
            lastMS = nil
            baseline.observe(nil, at: Double(input.ms) / 1000)
            verdict.reason = "读取不可用，保留上次结果"
            return verdict
        }
        let appOnly = input.status != "ok"
        if let lastMS, input.ms < lastMS { pendingKey = "" }
        lastMS = input.ms
        let item = FocusItem(input.app, appOnly ? "" : input.title)
        // 1.6.0 在启用标题识别但没有权限时跳过该帧，仅主动关闭时按应用分组。
        let skipBaseline = input.status == "noPermission" || (!appOnly && item.subject.isEmpty)
        baseline.observe(skipBaseline ? nil : item, at: Double(input.ms) / 1000)
        let old = baseline.items
        verdict.baselineTask = old.first?.name ?? ""
        verdict.baselineReturn = old.dropFirst().first(where: { $0.canReturn })?.name ?? ""

        let genericTitle = item.subject.isEmpty
        let key = appOnly ? "app:" + input.app : [input.app, input.window, genericTitle ? input.section : item.subject].joined(separator: "|")
        // 菜单不立项。同一窗口、同一标题内打开菜单，保留已经累计的停留时间。
        let transient = ["AXMenuItem", "AXMenu", "AXPopover", "AXSheet"].contains(input.role)
            || (genericTitle && ["AXRadioButton", "AXButton", "AXCheckBox"].contains(input.role))
        if !appOnly && transient {
            if pendingKey != key { pendingKey = "" }
            verdict.reason = "临时控件，保留原任务"
            return verdict
        }
        if !appOnly && genericTitle && input.section.isEmpty && input.title.isEmpty {
            pendingKey = ""
            verdict.reason = "没有可辨认的页面，暂不切换"
            return verdict
        }
        let name = appOnly ? input.app : (genericTitle && !input.section.isEmpty ? input.section : (!item.subject.isEmpty ? item.subject : input.app))
        let section = ["AXMenuItem", "AXCheckBox", "AXButton"].contains(input.role) ? "" : input.section
        let place = appOnly ? input.app : [input.app, item.subject, section].filter { !$0.isEmpty }.joined(separator: " · ")
        func ticket(_ text: String) -> String? {
            guard let range = text.range(of: #"(?i)\b[a-z]{2,12}-[0-9]{2,}\b"#, options: .regularExpression) else { return nil }
            return String(text[range]).lowercased()
        }
        func same(_ entry: Entry) -> Bool {
            if entry.key == key { return true }
            guard !appOnly, !genericTitle, !item.key.isEmpty, !entry.anchor.key.isEmpty else { return false }
            if let a = ticket(item.subject), let b = ticket(entry.anchor.subject) { return a == b }
            // 同名但不同窗的页面保守分开。同一份有扩展名的文档，允许跨应用引用。
            let document = [".pdf", ".docx", ".key", ".xlsx", ".pptx", ".md"].contains {
                item.subject.lowercased().hasSuffix($0) || entry.anchor.subject.lowercased().hasSuffix($0)
            }
            return document && item.key.count >= 5 && item.key == entry.anchor.key
        }
        let index = history.firstIndex(where: same)
        if pendingKey != key { pendingKey = key; pendingSince = input.ms }
        if index == 0 {
            verdict.reason = history[0].place == place ? "继续当前位置" : "同一任务，更新位置"
        } else if history.isEmpty || (input.ms - pendingSince >= (input.active ? 2000 : 5000)) {
            let next = index.map { history[$0].key } ?? key
            if let back = interrupted.lastIndex(of: next) {
                interrupted.removeSubrange(back...)
            } else if let current = history.first {
                interrupted.append(current.key)
            }
            if let index {
                let entry = history.remove(at: index)
                history.insert(entry, at: 0)
                verdict.reason = "回访已有位置"
            } else {
                history.insert(Entry(key: key, name: name, anchor: item, place: place, workPlace: ""), at: 0)
                if history.count > 12 {
                    let removed = history.removeLast()
                    interrupted.removeAll { $0 == removed.key }
                }
                verdict.reason = "接手新位置"
            }
        } else {
            verdict.reason = "短暂查看或等待更多证据" + (appOnly ? "（仅应用）" : "")
            return verdict
        }
        history[0].place = place
        if input.edited {
            history[0].workPlace = place
            history[0].workWindow = input.window
        } else if input.editKnown == true && history[0].workWindow == input.window {
            history[0].workPlace = ""
            history[0].workWindow = ""
        }
        if appOnly { verdict.reason += "（仅应用）" }
        verdict.task = history.first?.name ?? ""
        verdict.place = history.first?.place ?? ""
        if history.count > 1 {
            let prior = history.dropFirst().first(where: { $0.key == interrupted.last }) ?? history[1]
            verdict.returnEvidence = !prior.workPlace.isEmpty ? "unsaved" : prior.key == history[1].key ? "recent" : "history"
            verdict.returnTask = prior.name
            verdict.returnPlace = prior.workPlace.isEmpty ? prior.place : prior.workPlace
        } else {
            verdict.returnEvidence = nil
            verdict.returnTask = ""
            verdict.returnPlace = ""
        }
        return verdict
    }

    static func check() -> Bool {
        func sample(_ ms: Int, _ window: String, _ section: String, edited: Bool = false, active: Bool = true) -> HUDObservation {
            HUDObservation(ms: ms, kind: "sample", app: "App", window: window, title: window,
                           section: section, role: "", edited: edited, status: "ok", active: active)
        }
        var engine = DiagnosticEngine()
        guard engine.consume(sample(0, "W1", "表单", edited: true)).task == "W1" else { return false }
        guard engine.consume(sample(500, "W2", "参考")).task == "W1" else { return false }
        guard engine.consume(sample(1000, "W1", "表单")).task == "W1" else { return false }
        _ = engine.consume(sample(2000, "W3", "公告"))
        let switched = engine.consume(sample(4000, "W3", "公告"))
        guard switched.task == "W3", switched.returnTask == "W1", switched.returnPlace.contains("表单") else { return false }
        _ = engine.consume(sample(5000, "W4", "设计", edited: true))
        _ = engine.consume(sample(7000, "W4", "设计", edited: true))
        _ = engine.consume(sample(8000, "W1", "表单", edited: true))
        let revisit = engine.consume(sample(10000, "W1", "表单", edited: true))
        guard revisit.task == "W1", revisit.returnTask == "W4" else { return false }
        var gap = sample(11000, "", "")
        gap.kind = "gap"
        guard engine.consume(gap).task.isEmpty else { return false }
        _ = engine.consume(sample(12000, "W1", "甲", edited: true))
        _ = engine.consume(sample(13000, "W2", "乙", edited: true))
        let distinct = engine.consume(sample(15000, "W2", "乙", edited: true))
        guard distinct.task == "W2", distinct.returnTask == "W1" else { return false }
        var unavailable = sample(16000, "W5", "丢失")
        unavailable.status = "noPermission"
        guard engine.consume(unavailable).reason.contains("仅应用") else { return false }
        var linked = DiagnosticEngine()
        var first = sample(0, "A", "付款", edited: true)
        first.title = "付款 ABC-123"
        _ = linked.consume(first)
        var reference = sample(1000, "B", "合同")
        reference.app = "Browser"
        reference.title = "合同 ABC-123"
        guard linked.consume(reference).task == "付款 ABC-123" else { return false }
        var other = sample(2000, "C", "付款", edited: true)
        other.title = "付款 ABC-456"
        _ = linked.consume(other)
        other.ms = 4000
        let separated = linked.consume(other)
        guard separated.task == "付款 ABC-456", separated.returnPlace.contains("付款") else { return false }
        var reading = sample(5000, "D", "阅读", active: false)
        reading.title = "独立文档"
        _ = linked.consume(reading)
        reading.ms = 10000
        guard linked.consume(reading).task == "独立文档" else { return false }
        var stack = DiagnosticEngine()
        var time = 0
        func visit(_ name: String, _ engine: inout DiagnosticEngine, _ time: inout Int) -> HUDVerdict {
            _ = engine.consume(sample(time, name, ""))
            time += 2000
            let result = engine.consume(sample(time, name, ""))
            time += 1000
            return result
        }
        _ = visit("A", &stack, &time)
        _ = visit("B", &stack, &time)
        _ = visit("C", &stack, &time)
        guard visit("D", &stack, &time).returnTask == "C" else { return false }
        var panel = sample(time, "dialog", "临时选项")
        panel.title = ""
        panel.role = "AXRadioButton"
        for _ in 0..<10 {
            panel.ms = time
            guard stack.consume(panel).task == "D" else { return false }
            time += 1000
        }
        let back = visit("C", &stack, &time)
        guard back.returnTask == "B", back.returnEvidence == "history" else { return false }
        guard visit("B", &stack, &time).returnTask == "A" else { return false }
        var menu = DiagnosticEngine()
        _ = menu.consume(sample(0, "编辑", ""))
        _ = menu.consume(sample(1000, "查资料", ""))
        var action = sample(2000, "查资料", "复制")
        action.role = "AXMenuItem"
        guard menu.consume(action).task == "编辑" else { return false }
        let afterMenu = menu.consume(sample(3100, "查资料", ""))
        guard afterMenu.task == "查资料", afterMenu.returnEvidence == "recent" else { return false }
        var sections = DiagnosticEngine()
        var a = sample(0, "same", "甲")
        a.title = "App"
        _ = sections.consume(a)
        a.section = "乙"
        a.ms = 1000
        _ = sections.consume(a)
        a.ms = 3000
        return sections.consume(a).task == "乙"
    }
}
