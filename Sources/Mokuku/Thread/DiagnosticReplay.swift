import Foundation

/// 每次判定只使用当时的事件，回放不访问实时窗口。
struct HUDObservation: Codable, Equatable, Sendable {
    var ms: Int
    var kind: String
    var app = ""
    var window = ""
    var title = ""
    var section = ""
    var role = ""
    var edited = false
    var status = ""
    var active = false
    var source = ""
    var latencyMS = 0
    var pasteboardChanged = false
    var process = ""
    var editKnown: Bool?
    var titleStatus: String?
    var sampledMS: Int?
    var operation: Int?
    var target: Int?

    // 在保存前隐藏常见的凭据、邮箱和链接。
    static func clean(_ value: String) -> String {
        let compact = value.prefix(512).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let cleaned = compact.replacingOccurrences(of: #"(?i)(?:\w+://|www\.)\S+|\S+@\S+|(?:sk-|ghp_|github_pat_)[a-z0-9_-]{8,}|[a-z0-9_+/=-]{32,}|(?:token|password|secret|bearer|api[_-]?key)\s*[=: ]\s*\S+"#,
                                                   with: "…", options: .regularExpression)
        return String(cleaned.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(120))
    }
}

struct HUDRecord: Codable, Equatable, Sendable {
    var version = 1
    var rules: String? = "1.7.0"
    var seq: Int
    var event: HUDObservation
    var decision: HUDVerdict
}

struct HUDReplay: Sendable {
    let original: [HUDRecord]
    let rows: [HUDRecord]
    let mismatches: Int
    let changedLocations: Int

    init(_ records: [HUDRecord]) {
        original = records
        var engine = DiagnosticEngine()
        var differences = 0
        var locations = 0
        rows = records.map { stored in
            let actual = engine.consume(stored.event)
            let saved = stored.decision
            if actual != saved { differences += 1 }
            if actual.task != saved.task || actual.place != saved.place ||
                actual.returnTask != saved.returnTask || actual.returnPlace != saved.returnPlace { locations += 1 }
            return HUDRecord(seq: stored.seq, event: stored.event, decision: actual)
        }
        mismatches = differences
        changedLocations = locations
    }

    var summary: String {
        let samples = rows.filter { $0.event.kind == "sample" }
        let titles = samples.filter { !$0.event.title.isEmpty }.count
        return "\(samples.count) 次观察 · \(titles) 次有标题 · \(changedLocations) 条任务或位置变化"
    }

    /// 默认用会话内的稳定代号表达切换顺序，避免在控制台打印标题。
    func report(details: Bool) throws -> Data {
        var aliases = [String:String]()
        func label(_ text: String) -> String {
            if text.isEmpty || details { return text }
            if let known = aliases[text] { return known }
            let alias = "T\(aliases.count + 1)"
            aliases[text] = alias
            return alias
        }
        var changes = [[String:Any]]()
        var counts = [String:Int]()
        var prior = [String]()
        for row in rows {
            let e = row.event, d = row.decision
            counts[e.kind == "sample" ? e.status : e.kind, default:0] += 1
            let signature = [e.kind, e.app, e.window, e.title, e.section, e.role, e.status, e.titleStatus ?? "",
                             e.edited ? "edited" : (e.editKnown == true ? "saved" : ""), d.task, d.returnTask,
                             d.place, d.returnPlace, d.returnEvidence ?? "", d.reason, d.baselineTask, d.baselineReturn]
            if e.kind == "sample" && signature == prior { continue }
            prior = signature
            var item: [String:Any] = ["seq":row.seq, "ms":e.ms, "event":e.kind, "app":e.app, "window":e.window,
                "status":e.status, "role":e.role, "task":label(d.task), "return":label(d.returnTask),
                "at":label(d.place), "to":label(d.returnPlace), "reason":d.reason,
                "evidence":d.returnEvidence ?? "", "v160":label(d.baselineTask), "v160Return":label(d.baselineReturn)]
            if let operation = e.operation { item["operation"] = operation; item["target"] = e.target }
            if details { item["title"] = e.title; item["section"] = e.section }
            changes.append(item)
        }
        return try JSONSerialization.data(withJSONObject:["summary":summary, "counts":counts, "changes":changes,
            "replayDifferences":mismatches, "changedLocations":changedLocations,
            "durationMS":rows.last?.event.ms ?? 0], options:[.sortedKeys])
    }

    static func check() async -> Bool {
        guard DiagnosticEngine.check(), HUDObservation.clean("https://example.test/?code=xxx a@b.com") == "… …" else { return false }
        var engine = DiagnosticEngine()
        let event = HUDObservation(ms:0, kind:"sample", app:"Preview", window:"W1", title:"仅用于测试", status:"ok")
        let record = HUDRecord(seq:1, event:event, decision:engine.consume(event))
        let test = HUDReplay([record])
        var changed = record
        changed.decision.task = "injected"
        guard test.mismatches == 0, HUDReplay([changed]).mismatches == 1,
              let json = try? test.report(details:false),
              !String(decoding:json,as:UTF8.self).contains(event.title) else { return false }
        return await DiagnosticStore.check(record:record)
    }
}
