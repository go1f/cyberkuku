import Foundation

/// The window is evidence, never the task identifier.
struct FocusItem: Equatable, Sendable {
    let source: String
    let subject: String

    init(_ app: String, _ title: String = "") {
        source = app
        let clean = String(title.unicodeScalars.filter { $0.properties.generalCategory != .format })
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let noise = [app, "Google Chrome", "Microsoft Edge", "Safari", "飞书云文档", "飞书", "Lark",
                     "ChatGPT", "Codex", "Visual Studio Code", "Sublime Text", "预览", "新建标签页", "Untitled"]
        var parts = clean.replacingOccurrences(of: " – ", with: " - ").replacingOccurrences(of: " — ", with: " - ").components(separatedBy: " - ")
        while let last = parts.last, noise.contains(last) || last.hasPrefix("Sublime Text (") {
            parts.removeLast()
        }
        var text = parts.joined(separator: " - ")
        if text.hasPrefix("/") || text.hasPrefix("~/") {
            text = (text as NSString).lastPathComponent
        }
        if text.hasSuffix(" · GitHub") {
            text.removeLast(" · GitHub".count)
            if text.hasPrefix("GitHub - ") { text.removeFirst("GitHub - ".count) }
        }
        subject = String(text.prefix(120))
    }

    var key: String {
        var s = subject.lowercased()
        for ext in [".pdf", ".docx", ".key", ".pptx", ".xlsx", ".md", ".txt", ".html", ".rtf"] where s.hasSuffix(ext) {
            s.removeLast(ext.count)
        }
        return String(s.filter { $0.isLetter || $0.isNumber })
    }

    func matches(_ other: FocusItem) -> Bool {
        let a = key, b = other.key
        if a.isEmpty || b.isEmpty { return self == other }
        if a == b { return a.count >= 3 || source == other.source }
        let (short, long) = a.count < b.count ? (a,b) : (b,a)
        // Shared issue identifiers are stronger evidence than a shared project name.
        let pattern = #"(?i)\b[a-z]{2,12}-[0-9]{2,}\b"#
        func ticket(_ s: String) -> String? {
            s.range(of: pattern, options: .regularExpression).map { String(s[$0]).lowercased() }
        }
        if let x = ticket(subject), let y = ticket(other.subject) { return x == y }
        let digits: (String) -> String = { String($0.filter(\.isNumber)) }
        guard digits(a) == digits(b), short.count >= 4 else { return false }
        if long.contains(short), short.count * 2 >= long.count,
           short.contains(where: { !$0.isASCII }) || short.count >= 12 { return true }
        func pairs(_ s: String) -> Set<String> {
            Set(zip(s, s.dropFirst()).map { String([$0,$1]) })
        }
        let x = pairs(a), y = pairs(b)
        let overlap = x.intersection(y).count
        return overlap >= 5 && 2 * overlap >= x.count + y.count - (x.count + y.count) / 3
    }
}

struct OrbitTask: Identifiable, Equatable, Sendable {
    let id: Int
    let name: String
    var note: String
    var candidate = false
    var resumed = false
    var canReturn = false
}

struct FocusTrace {
    private struct Entry {
        var task: OrbitTask
        let anchor: FocusItem
        var last: FocusItem
    }
    private var history = [Entry]()
    private var next = 0
    private var pending: FocusItem?
    private var since = 0.0
    private(set) var started = 0.0
    private(set) var candidate: OrbitTask?
    var current: FocusItem? { history.first?.last }
    var items: [OrbitTask] {
        guard let first = history.first else { return [] }
        if let candidate { return [first.task, candidate] }
        guard history.count > 1 else { return [first.task] }
        var prior = history[1].task
        prior.note = history[1].last.source
        prior.canReturn = true
        return [first.task, prior]
    }

    mutating func resume(_ id: Int, at time: Double) {
        guard history.count > 1, history[1].task.id == id else { return }
        let item = history[1].last
        pending = item
        since = time - 3
        observe(item, at: time)
    }

    mutating func discard(_ id: Int) {
        history.removeAll { $0.task.id == id }
    }

    mutating func observe(_ item: FocusItem?, at time: Double) {
        if pending != item { pending = item; since = time; candidate = nil }
        guard let item, item != current else { return }
        // Never chain fuzzy matches through a succession of mildly similar titles.
        let index = history.firstIndex { $0.last == item || $0.anchor == item }
            ?? history.firstIndex { $0.anchor.matches(item) }
        if index == 0 {
            guard time - since >= 0.5 else { return }
            history[0].last = item
            return
        }
        let title = item.subject.isEmpty ? item.source : item.subject
        var task = index.map { history[$0].task } ?? OrbitTask(id: next, name: title, note: "")
        if !history.isEmpty && time - since < 2 {
            if time - since >= 0.5 {
                task.candidate = true
                candidate = task
            }
            return
        }
        candidate = nil
        if !history.isEmpty {
            history[0].task.resumed = false
            history[0].task.note = history[0].last.subject == history[0].task.name ? "" : history[0].last.subject
        }
        if let index {
            var entry = history.remove(at: index)
            entry.task.resumed = true
            entry.task.note = "上次停在 " + entry.last.source +
                (entry.last.subject == entry.task.name || entry.last.subject.isEmpty ? "" : " · " + entry.last.subject)
            entry.last = item
            history.insert(entry, at: 0)
        } else {
            history.insert(Entry(task: task, anchor: item, last: item), at: 0)
            next += 1
            if history.count > 12 { history.removeLast() }
        }
        started = time
    }
}

enum HUDRehearsal {
    static func frame(_ elapsed: Double) -> [OrbitTask] {
        var pay = OrbitTask(id: 0, name: "确认付款期限", note: "等财务确认能否改为 15 天")
        var news = OrbitTask(id: 1, name: "校对上线公告", note: "核对首页配图")
        switch elapsed {
        case ..<6: return [pay]
        case ..<9:
            news.candidate = true
            return [pay, news]
        case ..<17:
            pay.canReturn = elapsed >= 12
            pay.note = pay.canReturn ? "财务已回复" : "等财务回复"
            return [news, pay]
        case ..<24:
            pay.resumed = true
            pay.note = "回复采购，可改为 15 天"
            news.note = "还差首页配图"
            return [pay, news]
        default: return []
        }
    }

    static func snapshot(_ elapsed: Double) -> ContextSnapshot {
        let payIdle = ContextTask(
            id: 0,
            title: "确认付款期限",
            sourceApp: "飞书",
            detail: "等财务确认能否改为 15 天"
        )
        let payReturn = ContextTask(
            id: 0,
            title: "确认付款期限",
            sourceApp: "飞书",
            detail: "财务已回复",
            canReturn: true
        )
        let payResumed = ContextTask(
            id: 0,
            title: "确认付款期限",
            sourceApp: "飞书",
            detail: "上次停在 飞书 · 回复采购，可改为 15 天",
            isResumed: true
        )

        let newsCandidate = ContextTask(
            id: 1,
            title: "校对上线公告",
            sourceApp: "飞书云文档",
            detail: "核对首页配图",
            isCandidate: true
        )
        let newsCurrent = ContextTask(
            id: 1,
            title: "校对上线公告",
            sourceApp: "飞书云文档",
            detail: "核对首页配图"
        )
        let newsReturn = ContextTask(
            id: 1,
            title: "校对上线公告",
            sourceApp: "飞书云文档",
            detail: "还差首页配图",
            canReturn: true
        )

        let deckCurrent = ContextTask(
            id: 2,
            title: "修改周五演示",
            sourceApp: "Keynote",
            detail: "补充季度数据页"
        )
        let deckReturn = ContextTask(
            id: 2,
            title: "修改周五演示",
            sourceApp: "Keynote",
            detail: "补充季度数据页",
            canReturn: true
        )

        let feedbackCurrent = ContextTask(
            id: 3,
            title: "整理面试反馈",
            sourceApp: "Safari",
            detail: "汇总二面评分"
        )
        let feedbackReturn = ContextTask(
            id: 3,
            title: "整理面试反馈",
            sourceApp: "Safari",
            detail: "汇总二面评分",
            canReturn: true
        )

        switch elapsed {
        case ..<4:
            return ContextSnapshot(
                revision: 1,
                current: payIdle,
                primaryReturn: nil,
                recent: [],
                candidate: nil,
                justInterrupted: false,
                isDemo: true
            )
        case ..<7:
            return ContextSnapshot(
                revision: 2,
                current: payIdle,
                primaryReturn: nil,
                recent: [],
                candidate: newsCandidate,
                justInterrupted: false,
                isDemo: true
            )
        case ..<12:
            return ContextSnapshot(
                revision: 3,
                current: newsCurrent,
                primaryReturn: payReturn,
                recent: [],
                candidate: nil,
                justInterrupted: true,
                isDemo: true
            )
        case ..<17:
            return ContextSnapshot(
                revision: 4,
                current: deckCurrent,
                primaryReturn: newsReturn,
                recent: [payReturn, feedbackReturn],
                candidate: nil,
                justInterrupted: true,
                isDemo: true
            )
        case ..<21:
            return ContextSnapshot(
                revision: 5,
                current: feedbackCurrent,
                primaryReturn: deckReturn,
                recent: [newsReturn, payReturn],
                candidate: nil,
                justInterrupted: true,
                isDemo: true
            )
        case ..<26:
            return ContextSnapshot(
                revision: 6,
                current: payResumed,
                primaryReturn: newsReturn,
                recent: [deckReturn, feedbackReturn],
                candidate: nil,
                justInterrupted: false,
                isDemo: true
            )
        default:
            return .empty
        }
    }
}
