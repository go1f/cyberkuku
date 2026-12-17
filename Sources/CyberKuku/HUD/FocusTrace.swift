import Foundation

struct FocusItem: Identifiable, Equatable {
    let source: String
    let subject: String
    var id: String { source + "\n" + subject }

    init(_ app: String, _ title: String = "") {
        source = app
        let clean = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        subject = clean == app ? "" : String(clean.prefix(96))
    }
}

/// Monotonic times. Ignore quick pass-throughs, keep a sustained task through interruptions.
struct FocusTrace {
    private var pending: FocusItem?
    private var since = 0.0
    private var anchor: FocusItem?
    private var previous: FocusItem?
    private(set) var current: FocusItem?
    private(set) var started = 0.0

    var items: [FocusItem] {
        var seen = Set<String>()
        return [current, anchor, previous].compactMap { $0 }.filter { seen.insert($0.id).inserted }
    }

    mutating func observe(_ item: FocusItem?, at time: Double) {
        if pending != item {
            pending = item
            since = time
        }
        guard let item, item != current, current == nil || time - since >= 2 else { return }
        if let current {
            // A long call should not evict the task that led into it.
            let collaboration = ["飞书", "Lark", "Feishu"].contains(current.source)
            if since - started >= 15 && (!collaboration || anchor == nil) { anchor = current }
            previous = current
        }
        current = item
        started = since
    }
}

enum HUDRehearsal {
    static let task = FocusItem("DSH", "供应商安全评审")
    static let agent = FocusItem("Agent", "比对两版风险清单")
    static let meeting = FocusItem("飞书", "供应商周会")
    static let ready = FocusItem("Agent", "发现 3 处变化")
    static func frame(_ elapsed: Double) -> [FocusItem] {
        switch elapsed {
        case ..<5: [task, agent]
        case ..<12: [meeting, task, agent]
        case ..<18: [ready, task, meeting]
        case ..<24: [task, ready]
        default: []
        }
    }
}
