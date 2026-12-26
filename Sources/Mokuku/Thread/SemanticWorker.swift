import Foundation
import Security

// MARK: - 蜂窝三档流量频率 & 服务配置

enum ModelTrafficMode: String, CaseIterable, Identifiable, Sendable {
    case off
    case low
    case smart
    case unlimited

    var id: String { rawValue }

    var label: String {
        switch self {
        case .off: return "仅本机规则"
        case .low: return "低流量"
        case .smart: return "智能 · 推荐"
        case .unlimited: return "不限量 · 深度记忆"
        }
    }

    var detail: String {
        switch self {
        case .off: return "完全离线，零网络请求"
        case .low: return "已学会的分应用本地规则优先省流；仅在跨应用边界模糊或长标题难精简时调用"
        case .smart: return "稳定切窗合并调用，结合已沉淀的本地规则省流，提炼 4–6 字短标题与跨应用归并"
        case .unlimited: return "适合本机 Magpie 或高配额服务：高强度分析窗口焦点与应用内线索，持续提炼忙碌主线记忆与分应用省流规则"
        }
    }

    var coalesceDelayNanoseconds: UInt64 {
        switch self {
        case .off: return 0
        case .low: return 3_000_000_000
        case .smart: return 1_400_000_000
        case .unlimited: return 350_000_000
        }
    }
}

struct SemanticServiceConfig: Equatable, Sendable {
    var baseURL: String
    var model: String
    var trafficMode: ModelTrafficMode

    init(
        baseURL: String = "http://127.0.0.1:3425/v1",
        model: String = "group/bg-worker",
        trafficMode: ModelTrafficMode = .off
    ) {
        self.baseURL = baseURL
        self.model = model
        self.trafficMode = trafficMode
    }

    /// 一键接入本机 Magpie 并发工作池（绝不选用人工专用 DeepSeek 通道）。
    static let localMagpiePreset = SemanticServiceConfig(
        baseURL: "http://127.0.0.1:3425/v1",
        model: "group/bg-worker",
        trafficMode: .smart
    )

    enum ConfigError: LocalizedError, Equatable {
        case invalidURL
        case insecureRemoteURL
        case missingModel
        case missingRemoteAPIKey

        var errorDescription: String? {
            switch self {
            case .invalidURL: return "服务地址格式不正确，请填写完整 URL（如 http://127.0.0.1:3425/v1 或 https://...）"
            case .insecureRemoteURL: return "远端模型服务必须使用 HTTPS（仅本机回环地址允许 HTTP）"
            case .missingModel: return "请先填写模型名称（例如 group/bg-worker）"
            case .missingRemoteAPIKey: return "远端服务需要先填写并保存 API 密钥"
            }
        }
    }

    static func isLoopbackHost(_ host: String?) -> Bool {
        guard let raw = host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return false
        }
        let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return cleaned == "127.0.0.1" || cleaned == "localhost" || cleaned == "::1"
    }

    static func normalizedAccountKey(for baseURL: String) -> String {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comp = URLComponents(string: trimmed),
              let scheme = comp.scheme?.lowercased(),
              let host = comp.host?.lowercased() else {
            return trimmed.lowercased()
        }
        let portPart = comp.port.map { ":\($0)" } ?? ""
        var path = comp.path
        while path.hasSuffix("/") && path.count > 1 { path.removeLast() }
        if path == "/" { path = "" }
        return "\(scheme)://\(host)\(portPart)\(path)"
    }

    func validatedEndpointURL() throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let host = components.host, !host.isEmpty else {
            throw ConfigError.invalidURL
        }

        let loopback = Self.isLoopbackHost(host)
        if scheme == "http" {
            guard loopback else { throw ConfigError.insecureRemoteURL }
        } else if scheme != "https" {
            throw ConfigError.invalidURL
        }

        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            throw ConfigError.missingModel
        }

        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/chat/completions") {
            components.path = path
        } else if path.hasSuffix("/v1") {
            components.path = path + "/chat/completions"
        } else if path.isEmpty {
            components.path = "/v1/chat/completions"
        } else {
            components.path = path + "/chat/completions"
        }

        guard let url = components.url else {
            throw ConfigError.invalidURL
        }
        return url
    }
}

struct SemanticUsageStats: Equatable, Sendable {
    var dayKey: String
    var requestCount: Int
    var promptTokens: Int
    var completionTokens: Int
    var lastLatencyMS: Int
    var lastStatus: String
    var lastReason: String

    static func todayKey(now: Date = Date()) -> String {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }

    static let empty = SemanticUsageStats(
        dayKey: todayKey(),
        requestCount: 0,
        promptTokens: 0,
        completionTokens: 0,
        lastLatencyMS: 0,
        lastStatus: "仅本机规则",
        lastReason: ""
    )

    var compactSummary: String {
        if requestCount == 0 {
            return lastStatus
        }
        return "\(lastStatus) · 今日 \(requestCount) 次 · 输入 \(promptTokens) · 输出 \(completionTokens)"
    }
}

// MARK: - macOS Keychain 密钥托管（绝不写盘明文、绝不打印）

enum SemanticKeychain {
    private static let service = "com.kojyufu.mokuku.thread-model"

    static func loadKey(for baseURL: String) -> String {
        let account = SemanticServiceConfig.normalizedAccountKey(for: baseURL)
        guard !account.isEmpty else { return "" }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else {
            return ""
        }
        return key
    }

    static func hasKey(for baseURL: String) -> Bool {
        !loadKey(for: baseURL).isEmpty
    }

    @discardableResult
    static func saveKey(_ key: String, for baseURL: String) -> Bool {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return deleteKey(for: baseURL)
        }
        let account = SemanticServiceConfig.normalizedAccountKey(for: baseURL)
        guard !account.isEmpty, let data = trimmed.data(using: .utf8) else { return false }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(baseQuery as CFDictionary)

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func deleteKey(for baseURL: String) -> Bool {
        let account = SemanticServiceConfig.normalizedAccountKey(for: baseURL)
        guard !account.isEmpty else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

// MARK: - 提示词构造与严格 JSON 解析器

enum SemanticPromptCodec {
    private static let systemPrompt = """
你是 macOS 桌面伴侣 Mokuku（墨咕）的「刚才干嘛来着？」（Thread）任务连续性与记忆大脑。
根据给出的当前窗口细粒度线索、最近 3 个历史任务，以及墨咕长期记住的用户忙碌主线（memories），完成以下判断：
1. 判断当前窗口是否与某个历史任务属于「同一件事」（same_as_task），或是顺手瞥了一眼无关消息/网页（side_look），或是明确的新主线任务（new_task）。
2. 为当前正在推进的任务提炼极简中文漫画短标题（4 到 6 个汉字，如「青屿付款」「修登录跳」「飞书评审」），绝不照抄应用名、未读角标、日期或文件后缀。
3. 若识别出用户正在长期推进的忙碌主线，或输入中 deep_distill=true，可补充：
   - mainline_summary（不超过 32 字，说明用户正在忙什么）与 mainline_keywords（2-5 个短词）；
   - app_rule（可选）：当发现该应用存在可复用的固定后缀/前缀/空白壳子词或更准确的线索字段时，给出可落盘到本机的省流识别规则，供以后零 token 直接清洗！app_rule 内严禁包含具体人名、邮箱、URL、文件路径或单号。

严格规则：
- 只输出合法 JSON 对象，不要输出任何额外解释。
- relation 只能取 "same_as_task"、"new_task"、"side_look" 之一。
- merge_into_id 仅在 relation 为 "same_as_task" 时填写，且必须严格来自 history[].id 整数列表；其余情况为 null。
- reason 不超过 18 个汉字，仅陈述可核验证据。
- 严禁根据 memories 或纯应用名臆造不存在于当前窗口证据里的主题（如看到空白标题、应用名壳子或系统资源告警绝不可强行套用“内存占用高”等旧记忆）；系统诊断、弹窗或按钮状态提示一律判为 side_look，不得作为主线短标题。
- 只要 raw_title 带有明显可复用的固定应用后缀/前缀（如 " — DeepSeek Harness"、" - Google Chrome"）或空白壳子词，无论 deep_distill 是否为 true 都主动给出简洁的 app_rule 帮助本机省流。
- app_rule.preferred_source 只能取 "windowTitle"|"section"|"documentHint"|"webHostHint"|"firstClue"。无明显可复用规律时 app_rule 填 null。

输出格式：
{"relation":"new_task","merge_into_id":null,"short_title":"4到6字短标题","reason":"18字内依据","mainline_summary":"可选32字内主线理解","mainline_keywords":["可选关键词"],"app_rule":null}
"""

    struct PayloadTask: Encodable {
        let id: Int
        let title: String
        let app: String
        let places: [String]
    }

    struct PayloadCurrent: Encodable {
        let id: Int
        let title: String
        let raw_title: String
        let app: String
        let bundle_id: String
        let section: String
        let document: String
        let web_host: String
        let clues: [String]
        let focused_role: String
        let scene_tag: String
        let interruption: String
        let edited: Bool
    }

    struct PayloadMemory: Encodable {
        let title: String
        let summary: String
        let apps: [String]
        let keywords: [String]
    }

    struct UserEnvelope: Encodable {
        let current: PayloadCurrent
        let history: [PayloadTask]
        let memories: [PayloadMemory]
        let deep_distill: Bool
    }

    struct ChatMessage: Encodable {
        let role: String
        let content: String
    }

    struct ChatRequestBody: Encodable {
        let model: String
        let messages: [ChatMessage]
        let temperature: Double
        let max_tokens: Int
    }

    static func buildRequestBody(
        config: SemanticServiceConfig,
        snapshot: ContextSnapshot,
        signal: ContextSignal?,
        memories: [MainlineMemory] = [],
        enrichment: SignalEnrichment? = nil,
        deepDistill: Bool = false
    ) throws -> Data {
        let current = snapshot.current ?? ContextTask(id: 0, title: "未知任务", sourceApp: "")
        let historyTasks = Array(snapshot.allReturnable.prefix(3))

        let safeSignal: ContextSignal? = (signal?.isSensitive == true) ? nil : signal
        let safeClues = (safeSignal?.clues ?? [])
            .filter { !$0.isEmpty && !ContextEventSource.isSensitiveText($0) }
            .prefix(4)
        let envelope = UserEnvelope(
            current: PayloadCurrent(
                id: current.id,
                title: current.title,
                raw_title: safeSignal?.windowTitle ?? "",
                app: current.sourceApp,
                bundle_id: safeSignal?.bundleID ?? "",
                section: safeSignal?.section ?? "",
                document: safeSignal?.documentHint ?? "",
                web_host: safeSignal?.webHostHint ?? "",
                clues: Array(safeClues),
                focused_role: safeSignal?.focusedRole ?? "",
                scene_tag: enrichment?.sceneTag ?? snapshot.lastSceneTag,
                interruption: (enrichment?.interruptionKind ?? snapshot.lastInterruptionKind).rawValue,
                edited: safeSignal?.isEdited ?? false
            ),
            history: historyTasks.map { task in
                PayloadTask(
                    id: task.id,
                    title: task.displayTitle,
                    app: task.sourceApp,
                    places: task.locations.prefix(3).map { loc in
                        loc.label.isEmpty ? loc.app : "\(loc.app)·\(loc.label)"
                    }
                )
            },
            memories: memories.prefix(6).map { mem in
                PayloadMemory(
                    title: mem.shortTitle,
                    summary: mem.summary,
                    apps: Array(mem.apps.prefix(4)),
                    keywords: Array(mem.keywords.prefix(6))
                )
            },
            deep_distill: deepDistill
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let userJSON = String(data: try encoder.encode(envelope), encoding: .utf8) ?? "{}"

        let body = ChatRequestBody(
            model: config.model.trimmingCharacters(in: .whitespacesAndNewlines),
            messages: [
                ChatMessage(role: "system", content: systemPrompt),
                ChatMessage(role: "user", content: userJSON)
            ],
            temperature: 0.1,
            max_tokens: deepDistill ? 320 : 220
        )
        return try encoder.encode(body)
    }

    /// 供设置页「预览发送内容」弹窗查看的格式化 JSON（绝不含 API 密钥与敏感内容）。
    static func previewPayload(
        config: SemanticServiceConfig,
        snapshot: ContextSnapshot,
        signal: ContextSignal?,
        memories: [MainlineMemory] = [],
        enrichment: SignalEnrichment? = nil
    ) -> String {
        let effectiveSnap: ContextSnapshot
        if snapshot.current != nil {
            effectiveSnap = snapshot
        } else {
            effectiveSnap = sampleTestSnapshot()
        }
        guard let raw = try? buildRequestBody(
            config: config,
            snapshot: effectiveSnap,
            signal: signal,
            memories: memories,
            enrichment: enrichment,
            deepDistill: config.trafficMode == .unlimited
        ),
              let obj = try? JSONSerialization.jsonObject(with: raw),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: pretty, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    static func sampleTestSnapshot() -> ContextSnapshot {
        ContextSnapshot(
            revision: 1,
            current: ContextTask(id: 2, title: "青屿合同原文.pdf - Google Chrome", sourceApp: "Google Chrome"),
            primaryReturn: ContextTask(
                id: 1,
                title: "DSH · 确认青屿付款条款",
                sourceApp: "DSH",
                canReturn: true,
                locations: [TaskLocation(app: "DSH", label: "青屿评审 · 付款条款", edited: true)]
            ),
            recent: [],
            candidate: nil,
            justInterrupted: true,
            isDemo: false,
            structuralRevision: 1
        )
    }

    enum ParseError: LocalizedError {
        case missingChoiceContent
        case invalidJSONObject
        case invalidPayloadStructure

        var errorDescription: String? {
            switch self {
            case .missingChoiceContent: return "模型返回中缺少有效内容"
            case .invalidJSONObject: return "模型未按 JSON 格式返回"
            case .invalidPayloadStructure: return "模型返回的 JSON 缺少必需字段"
            }
        }
    }

    private struct RawChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
            }
            let message: Message?
        }
        struct Usage: Decodable {
            let prompt_tokens: Int?
            let completion_tokens: Int?
        }
        let choices: [Choice]?
        let usage: Usage?
    }

    private struct RawAppRulePayload: Decodable {
        let app_name: String?
        let bundle_id: String?
        let preferred_source: String?
        let strip_suffixes: [String]?
        let strip_prefixes: [String]?
        let ignore_titles: [String]?
        let rationale: String?
        let confidence: Double?
    }

    private struct RawJudgmentPayload: Decodable {
        let relation: String?
        let merge_into_id: Int?
        let short_title: String?
        let future_hint: String?
        let reason: String?
        let mainline_summary: String?
        let mainline_keywords: [String]?
        let app_rule: RawAppRulePayload?
    }

    static func parseChatResponse(
        _ data: Data,
        targetTaskID: Int,
        baseRevision: Int,
        allowedMergeIDs: Set<Int>,
        promptCharEstimate: Int = 600,
        currentAppName: String = "",
        currentBundleID: String? = nil
    ) throws -> (judgment: SemanticJudgment, promptTokens: Int, completionTokens: Int) {
        let response = try JSONDecoder().decode(RawChatResponse.self, from: data)
        guard let rawContent = response.choices?.first?.message?.content?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawContent.isEmpty else {
            throw ParseError.missingChoiceContent
        }

        let jsonString = extractOutermostJSONObject(from: rawContent)
        guard let jsonData = jsonString.data(using: .utf8) else {
            throw ParseError.invalidJSONObject
        }

        let decoded: RawJudgmentPayload
        do {
            decoded = try JSONDecoder().decode(RawJudgmentPayload.self, from: jsonData)
        } catch {
            throw ParseError.invalidPayloadStructure
        }

        let normalizedRelation = (decoded.relation ?? "new_task").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let relation: SemanticJudgment.Relation
        var mergeID: Int? = nil

        switch normalizedRelation {
        case "same_as_task", "sameastask", "same":
            if let candidateMerge = decoded.merge_into_id,
               candidateMerge != targetTaskID,
               allowedMergeIDs.contains(candidateMerge) {
                relation = .sameAsTask
                mergeID = candidateMerge
            } else {
                // 严禁模型伪造不在发送列表中的任务 ID；越权则安全降级为 newTask
                relation = .newTask
                mergeID = nil
            }
        case "side_look", "temporarysidelook", "sidelook", "temporary_side_look":
            relation = .temporarySideLook
        default:
            relation = .newTask
        }

        let cleanedShortTitle = sanitizeShortTitle(decoded.short_title)
        let cleanedFuture = sanitizeShortTitle(decoded.future_hint)
        let cleanedReason = sanitizeReason(decoded.reason)
        let cleanedSummary = sanitizeSummary(decoded.mainline_summary)
        let cleanedKeywords = sanitizeKeywords(decoded.mainline_keywords)
        let suggestedRule = sanitizeAppRule(
            decoded.app_rule,
            fallbackAppName: currentAppName,
            fallbackBundleID: currentBundleID
        )

        let promptTokens = response.usage?.prompt_tokens ?? max(1, promptCharEstimate / 2)
        let completionTokens = response.usage?.completion_tokens ?? max(1, rawContent.count / 2)

        let judgment = SemanticJudgment(
            targetTaskID: targetTaskID,
            baseRevision: baseRevision,
            relation: relation,
            mergeIntoTaskID: mergeID,
            shortTitle: cleanedShortTitle,
            futureHint: cleanedFuture,
            reason: cleanedReason,
            mainlineSummary: cleanedSummary,
            mainlineKeywords: cleanedKeywords,
            suggestedAppRule: suggestedRule
        )
        return (judgment, promptTokens, completionTokens)
    }

    private static func sanitizeSummary(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4, !ContextEventSource.isSensitiveText(trimmed) else { return nil }
        return trimmed.count > 64 ? String(trimmed.prefix(63)) + "…" : trimmed
    }

    private static func sanitizeKeywords(_ raw: [String]?) -> [String] {
        guard let raw else { return [] }
        var seen: Set<String> = []
        var out: [String] = []
        for item in raw {
            let clean = item
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard (2...18).contains(clean.count), !ContextEventSource.isSensitiveText(clean) else { continue }
            if seen.insert(clean.lowercased()).inserted {
                out.append(clean)
                if out.count >= 6 { break }
            }
        }
        return out
    }

    private static func sanitizeAppRule(
        _ raw: RawAppRulePayload?,
        fallbackAppName: String,
        fallbackBundleID: String?
    ) -> AppRecognitionRule? {
        guard let raw else { return nil }
        let appName = (raw.app_name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? fallbackAppName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appName.isEmpty else { return nil }

        let bundleID = (raw.bundle_id?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? fallbackBundleID
        guard !ContextEventSource.isSensitiveApp(bundleID: bundleID, appName: appName) else { return nil }

        let source = AppRecognitionRule.PreferredSource(rawValue: raw.preferred_source ?? "") ?? .windowTitle
        let filterTerms: ([String]?) -> [String] = { list in
            guard let list else { return [] }
            return list.compactMap { term -> String? in
                let trimmed = term.replacingOccurrences(of: "\n", with: " ")
                let nonBlank = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !nonBlank.isEmpty, nonBlank.count <= 32, !ContextEventSource.isSensitiveText(nonBlank) else {
                    return nil
                }
                return trimmed
            }
        }
        let suffixes = filterTerms(raw.strip_suffixes)
        let prefixes = filterTerms(raw.strip_prefixes)
        let ignores = filterTerms(raw.ignore_titles)
        // 拒绝空洞无意义的规则建议
        guard !suffixes.isEmpty || !prefixes.isEmpty || !ignores.isEmpty || source != .windowTitle else {
            return nil
        }

        let confidence = min(1.0, max(0.0, raw.confidence ?? 0.72))
        let rationale = sanitizeReason(raw.rationale)
        return AppRecognitionRule(
            appName: appName,
            bundleID: bundleID,
            stripSuffixes: suffixes,
            stripPrefixes: prefixes,
            preferredSource: source,
            ignoreTitles: ignores,
            rationale: rationale,
            confidence: confidence
        )
    }

    private static func extractOutermostJSONObject(from text: String) -> String {
        var cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: .newlines)
            let stripped = lines.filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
            cleaned = stripped.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let start = cleaned.firstIndex(of: "{"),
              let end = cleaned.lastIndex(of: "}") ,
              start <= end else {
            return cleaned
        }
        return String(cleaned[start...end])
    }

    private static func sanitizeShortTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "「」『』\"'《》【】[]。！!？?，,·：:")))
        guard trimmed.count >= 2 else { return nil }
        if trimmed.count > 12 {
            return String(trimmed.prefix(12))
        }
        return trimmed
    }

    private static func sanitizeReason(_ raw: String?) -> String {
        guard let raw else { return "" }
        let trimmed = raw
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count > 28 {
            return String(trimmed.prefix(27)) + "…"
        }
        return trimmed
    }
}

// MARK: - 异步语义工作协程（单并发槽 + 最新批次合并 + 本机回环免代理直连）

actor SemanticWorker {
    private struct PendingRequest {
        let snapshot: ContextSnapshot
        let signal: ContextSignal?
        let memories: [MainlineMemory]
        let enrichment: SignalEnrichment?
        let deepDistill: Bool
        let dedupKey: String
        let onResult: @Sendable (SemanticJudgment?, SemanticUsageStats) -> Void
    }

    private var config = SemanticServiceConfig()
    private var apiKey = ""
    private var stats = SemanticUsageStats.empty
    private var epoch = 0
    private var inFlightTask: Task<Void, Never>?
    private var debounceTask: Task<Void, Never>?
    private var pending: PendingRequest?
    private var lastSubmittedKey: String = ""

    private let loopbackSession: URLSession
    private let remoteSession: URLSession

    init() {
        let localCfg = URLSessionConfiguration.ephemeral
        localCfg.timeoutIntervalForRequest = 18
        localCfg.timeoutIntervalForResource = 22
        localCfg.waitsForConnectivity = false
        // 本机回环（如 Magpie 127.0.0.1:3425）显式绕过 macOS 系统代理，杜绝假超时
        localCfg.connectionProxyDictionary = [:]
        self.loopbackSession = URLSession(configuration: localCfg)

        let remoteCfg = URLSessionConfiguration.ephemeral
        remoteCfg.timeoutIntervalForRequest = 18
        remoteCfg.timeoutIntervalForResource = 22
        remoteCfg.waitsForConnectivity = false
        self.remoteSession = URLSession(configuration: remoteCfg)
    }

    func updateConfig(_ newConfig: SemanticServiceConfig, apiKey: String) {
        let changed = (newConfig != config || apiKey != self.apiKey)
        config = newConfig
        self.apiKey = apiKey
        if changed {
            cancelPending()
            lastSubmittedKey = ""
            stats.lastStatus = newConfig.trafficMode == .off ? "仅本机规则" : "就绪 · \(newConfig.trafficMode.label)"
        }
    }

    func cancelPending() {
        epoch &+= 1
        debounceTask?.cancel()
        debounceTask = nil
        inFlightTask?.cancel()
        inFlightTask = nil
        pending = nil
    }

    func currentStats() -> SemanticUsageStats {
        rollDayIfNeeded()
        return stats
    }

    func submit(
        snapshot: ContextSnapshot,
        signal: ContextSignal?,
        memories: [MainlineMemory] = [],
        enrichment: SignalEnrichment? = nil,
        localRuleMatched: Bool = false,
        onResult: @escaping @Sendable (SemanticJudgment?, SemanticUsageStats) -> Void
    ) {
        rollDayIfNeeded()
        guard config.trafficMode != .off else {
            stats.lastStatus = "仅本机规则"
            return
        }
        guard !snapshot.isDemo, let current = snapshot.current else { return }
        if signal?.isSensitive == true || signal?.isTransientDialog == true { return }

        // 零证据防幻觉门禁：窗口标题、分区、文档、域名、线索全为空且标题仅剩应用名壳子时，绝不调用 LLM 防止套用旧记忆臆造主题。
        if let sig = signal {
            let hasAnyTextEvidence =
                !sig.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                !sig.section.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                !sig.documentHint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                !sig.webHostHint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                sig.clues.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if !hasAnyTextEvidence && current.title.trimmingCharacters(in: .whitespacesAndNewlines) == current.sourceApp.trimmingCharacters(in: .whitespacesAndNewlines) {
                return
            }
        }

        // 低流量模式：若已命中本地学会的清洗规则且短标题清楚，直接省流零调用
        if config.trafficMode == .low && !shouldCallInLowTrafficMode(snapshot: snapshot, current: current, localRuleMatched: localRuleMatched) {
            return
        }

        // 不限量·深度记忆模式：纳入网页域与深层 clues，哪怕在同一应用内切换标签/对话也会高频提炼主线记忆与分应用规则
        let deepDistill = (config.trafficMode == .unlimited)
        let dedupKey: String
        if deepDistill {
            let cluesKey = (signal?.clues ?? []).prefix(3).joined(separator: ",")
            dedupKey = "\(snapshot.structuralRevision)|\(current.id)|\(current.title)|\(signal?.section ?? "")|\(signal?.webHostHint ?? "")|\(cluesKey)"
        } else {
            dedupKey = "\(snapshot.structuralRevision)|\(current.id)|\(current.title)|\(signal?.section ?? "")"
        }
        guard dedupKey != lastSubmittedKey else { return }

        let request = PendingRequest(
            snapshot: snapshot,
            signal: signal,
            memories: memories,
            enrichment: enrichment,
            deepDistill: deepDistill,
            dedupKey: dedupKey,
            onResult: onResult
        )
        pending = request

        debounceTask?.cancel()
        let delayNS = config.trafficMode.coalesceDelayNanoseconds
        let runEpoch = epoch
        debounceTask = Task {
            if delayNS > 0 {
                try? await Task.sleep(nanoseconds: delayNS)
            }
            guard !Task.isCancelled else { return }
            await self.drainIfIdle(expectedEpoch: runEpoch)
        }
    }

    func testConnection(config: SemanticServiceConfig, apiKey: String) async -> (ok: Bool, summary: String, latencyMS: Int) {
        let start = ProcessInfo.processInfo.systemUptime
        do {
            let endpoint = try config.validatedEndpointURL()
            let loopback = SemanticServiceConfig.isLoopbackHost(endpoint.host)
            if !loopback && apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw SemanticServiceConfig.ConfigError.missingRemoteAPIKey
            }
            let sampleSnap = SemanticPromptCodec.sampleTestSnapshot()
            let bodyData = try SemanticPromptCodec.buildRequestBody(config: config, snapshot: sampleSnap, signal: nil)
            let data = try await sendHTTP(endpoint: endpoint, loopback: loopback, apiKey: apiKey, body: bodyData)
            let allowed = Set(sampleSnap.allReturnable.map(\.id))
            let parsed = try SemanticPromptCodec.parseChatResponse(
                data,
                targetTaskID: sampleSnap.current?.id ?? 2,
                baseRevision: sampleSnap.structuralRevision,
                allowedMergeIDs: allowed,
                promptCharEstimate: bodyData.count
            )
            let ms = max(1, Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
            let titleNote = parsed.judgment.shortTitle.map { "短标题「\($0)」" } ?? "已解析"
            let mergeNote = parsed.judgment.relation == .sameAsTask ? "，成功归并跨应用合同" : ""
            return (true, "连接成功（\(ms) ms）· \(titleNote)\(mergeNote)", ms)
        } catch {
            let ms = max(1, Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
            return (false, friendlyErrorMessage(error), ms)
        }
    }

    // MARK: - 内部调度与网络执行

    private func drainIfIdle(expectedEpoch: Int) async {
        guard expectedEpoch == epoch, inFlightTask == nil, let next = pending else { return }
        pending = nil
        guard next.snapshot.current != nil else { return }

        lastSubmittedKey = next.dedupKey

        let activeConfig = config
        let activeKey = apiKey
        inFlightTask = Task {
            await self.execute(request: next, config: activeConfig, apiKey: activeKey, expectedEpoch: expectedEpoch)
        }
    }

    private func execute(
        request: PendingRequest,
        config: SemanticServiceConfig,
        apiKey: String,
        expectedEpoch: Int
    ) async {
        defer {
            inFlightTask = nil
            if expectedEpoch == epoch, pending != nil {
                Task { await self.drainIfIdle(expectedEpoch: expectedEpoch) }
            }
        }

        guard let current = request.snapshot.current else { return }
        let start = ProcessInfo.processInfo.systemUptime

        do {
            let endpoint = try config.validatedEndpointURL()
            let loopback = SemanticServiceConfig.isLoopbackHost(endpoint.host)
            if !loopback && apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw SemanticServiceConfig.ConfigError.missingRemoteAPIKey
            }

            let bodyData = try SemanticPromptCodec.buildRequestBody(
                config: config,
                snapshot: request.snapshot,
                signal: request.signal,
                memories: request.memories,
                enrichment: request.enrichment,
                deepDistill: request.deepDistill
            )
            let data = try await sendHTTP(endpoint: endpoint, loopback: loopback, apiKey: apiKey, body: bodyData)
            guard expectedEpoch == epoch, !Task.isCancelled else { return }

            let allowedIDs = Set(request.snapshot.allReturnable.map(\.id))
            let parsed = try SemanticPromptCodec.parseChatResponse(
                data,
                targetTaskID: current.id,
                baseRevision: request.snapshot.structuralRevision,
                allowedMergeIDs: allowedIDs,
                promptCharEstimate: bodyData.count,
                currentAppName: request.signal?.appName ?? current.sourceApp,
                currentBundleID: request.signal?.bundleID
            )

            rollDayIfNeeded()
            let ms = max(1, Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
            stats.requestCount += 1
            stats.promptTokens += parsed.promptTokens
            stats.completionTokens += parsed.completionTokens
            stats.lastLatencyMS = ms
            stats.lastStatus = "在线 · \(ms) ms"
            stats.lastReason = parsed.judgment.reason

            request.onResult(parsed.judgment, stats)
        } catch is CancellationError {
            return
        } catch {
            guard expectedEpoch == epoch else { return }
            rollDayIfNeeded()
            stats.lastStatus = "已退回本机（\(friendlyShortError(error))）"
            request.onResult(nil, stats)
        }
    }

    private func sendHTTP(endpoint: URL, loopback: Bool, apiKey: String, body: Data) async throws -> Data {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            req.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        }
        req.httpBody = body

        let session = loopback ? loopbackSession : remoteSession
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(http.statusCode) else {
            let serverMsg = extractServerError(from: data) ?? "HTTP \(http.statusCode)"
            throw NSError(domain: "SemanticWorker", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: serverMsg])
        }
        return data
    }

    private func shouldCallInLowTrafficMode(snapshot: ContextSnapshot, current: ContextTask, localRuleMatched: Bool) -> Bool {
        // 已命中学过的本地清洗规则且标题已够精简时，零调用省流量
        if localRuleMatched && current.title.count <= 10 && snapshot.allReturnable.isEmpty {
            return false
        }
        // 1) 长标题需要精简；2) 仅应用名缺乏语义；3) 存在历史任务可能需要跨应用归并
        if current.shortTitle == nil && current.title.count > 8 { return true }
        if current.title == current.sourceApp && !snapshot.allReturnable.isEmpty { return true }
        if !snapshot.allReturnable.isEmpty && current.shortTitle == nil { return true }
        return false
    }

    private func rollDayIfNeeded() {
        let today = SemanticUsageStats.todayKey()
        if stats.dayKey != today {
            stats.dayKey = today
            stats.requestCount = 0
            stats.promptTokens = 0
            stats.completionTokens = 0
        }
    }

    private func extractServerError(from data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
            return String(msg.prefix(80))
        }
        if let msg = obj["message"] as? String {
            return String(msg.prefix(80))
        }
        return nil
    }

    private func friendlyShortError(_ error: Error) -> String {
        if let urlErr = error as? URLError {
            switch urlErr.code {
            case .timedOut: return "超时"
            case .cannotConnectToHost, .notConnectedToInternet, .networkConnectionLost: return "离线"
            default: return "网络异常"
            }
        }
        if let cfgErr = error as? SemanticServiceConfig.ConfigError {
            return cfgErr.localizedDescription
        }
        let nsErr = error as NSError
        if nsErr.domain == "SemanticWorker" {
            return "HTTP \(nsErr.code)"
        }
        return "解析失败"
    }

    private func friendlyErrorMessage(_ error: Error) -> String {
        if let cfgErr = error as? SemanticServiceConfig.ConfigError {
            return cfgErr.localizedDescription
        }
        if let urlErr = error as? URLError {
            switch urlErr.code {
            case .timedOut: return "请求超时（18 秒），请检查模型网关响应速度"
            case .cannotConnectToHost: return "无法连接到服务地址，请确认本机网关或网络已启动"
            case .notConnectedToInternet: return "当前无网络连接，已自动保持本机规则"
            default: return "网络请求失败：\(urlErr.localizedDescription)"
            }
        }
        return error.localizedDescription
    }

    // MARK: - 离线确定性自检

    static func check() async -> Bool {
        // 1. URL 安全校验：允许本机回环 HTTP、允许远端 HTTPS、拦截远端明文 HTTP
        let localCfg = SemanticServiceConfig(baseURL: "http://127.0.0.1:3425/v1", model: "group/bg-worker", trafficMode: .smart)
        guard (try? localCfg.validatedEndpointURL().absoluteString) == "http://127.0.0.1:3425/v1/chat/completions" else {
            return false
        }
        let remoteHTTPS = SemanticServiceConfig(baseURL: "https://api.example.com/v1", model: "gpt-4o-mini", trafficMode: .low)
        guard (try? remoteHTTPS.validatedEndpointURL().absoluteString) == "https://api.example.com/v1/chat/completions" else {
            return false
        }
        let insecureRemote = SemanticServiceConfig(baseURL: "http://api.example.com/v1", model: "gpt-4o-mini", trafficMode: .smart)
        do {
            _ = try insecureRemote.validatedEndpointURL()
            return false
        } catch let err as SemanticServiceConfig.ConfigError {
            guard err == .insecureRemoteURL else { return false }
        } catch {
            return false
        }

        // 2. 预览负载不含任何密钥且结构合法
        let preview = SemanticPromptCodec.previewPayload(
            config: localCfg,
            snapshot: SemanticPromptCodec.sampleTestSnapshot(),
            signal: nil
        )
        guard preview.contains("group/bg-worker"),
              preview.contains("青屿"),
              !preview.contains("Bearer") else {
            return false
        }

        // 3. 严格 JSON 与 Markdown 代码块解析 + 伪造 merge_into_id 防御
        let validFenced = Data("""
        {"choices":[{"message":{"content":"```json\\n{\\"relation\\":\\"same_as_task\\",\\"merge_into_id\\":1,\\"short_title\\":\\"青屿付款\\",\\"reason\\":\\"同单据查合同\\"}\\n```"}}],"usage":{"prompt_tokens":210,"completion_tokens":32}}
        """.utf8)
        guard let parsed1 = try? SemanticPromptCodec.parseChatResponse(
            validFenced,
            targetTaskID: 2,
            baseRevision: 5,
            allowedMergeIDs: [1]
        ),
        parsed1.judgment.relation == .sameAsTask,
        parsed1.judgment.mergeIntoTaskID == 1,
        parsed1.judgment.shortTitle == "青屿付款",
        parsed1.judgment.baseRevision == 5,
        parsed1.promptTokens == 210,
        parsed1.completionTokens == 32 else {
            return false
        }

        let forgedMerge = Data("""
        {"choices":[{"message":{"content":"{\\"relation\\":\\"same_as_task\\",\\"merge_into_id\\":999,\\"short_title\\":\\"「超长测试短标题超过十二个字符会被截断」\\",\\"reason\\":\\"测试越权ID\\"}"}}]}
        """.utf8)
        guard let parsed2 = try? SemanticPromptCodec.parseChatResponse(
            forgedMerge,
            targetTaskID: 2,
            baseRevision: 5,
            allowedMergeIDs: [1]
        ),
        parsed2.judgment.relation == .newTask,
        parsed2.judgment.mergeIntoTaskID == nil,
        (parsed2.judgment.shortTitle?.count ?? 0) <= 12 else {
            return false
        }

        // 4. V2.2 深度记忆提炼 + 分应用省流规则解析校验
        let distilledJSON = Data("""
        {"choices":[{"message":{"content":"{\\"relation\\":\\"new_task\\",\\"merge_into_id\\":null,\\"short_title\\":\\"飞书合同审\\",\\"reason\\":\\"飞书群讨论付款条款\\",\\"mainline_summary\\":\\"推进青屿合同与付款条款评审\\",\\"mainline_keywords\\":[\\"青屿\\",\\"合同\\",\\"付款\\"],\\"app_rule\\":{\\"preferred_source\\":\\"firstClue\\",\\"strip_suffixes\\":[\\" - 飞书\\"],\\"strip_prefixes\\":[\\"(1) \\"],\\"ignore_titles\\":[\\"消息\\",\\"搜索\\"],\\"rationale\\":\\"飞书空壳标题优先取线索\\",\\"confidence\\":0.88}}"}}],"usage":{"prompt_tokens":260,"completion_tokens":64}}
        """.utf8)
        guard let parsedDistilled = try? SemanticPromptCodec.parseChatResponse(
            distilledJSON,
            targetTaskID: 3,
            baseRevision: 7,
            allowedMergeIDs: [],
            currentAppName: "飞书",
            currentBundleID: "com.electron.lark"
        ),
        parsedDistilled.judgment.shortTitle == "飞书合同审",
        parsedDistilled.judgment.mainlineSummary == "推进青屿合同与付款条款评审",
        parsedDistilled.judgment.mainlineKeywords == ["青屿", "合同", "付款"],
        let rule = parsedDistilled.judgment.suggestedAppRule,
        rule.bundleID == "com.electron.lark",
        rule.preferredSource == .firstClue,
        rule.stripSuffixes == [" - 飞书"],
        rule.ignoreTitles == ["消息", "搜索"] else {
            return false
        }

        // 5. V2.3.1 raw_title 透传校验（解锁 DeepSeek Harness 等应用规则提炼）+ 零证据防幻觉门禁
        let dshSignal = ContextSignal(
            timestamp: 10,
            pid: 333,
            bundleID: "com.deepseek.dsh",
            appName: "DeepSeek Harness",
            windowTitle: "重构登录流程 — DeepSeek Harness",
            trigger: .axTitle
        )
        let dshSnap = ContextSnapshot(
            revision: 1,
            current: ContextTask(id: 1, title: "重构登录流程", sourceApp: "DeepSeek Harness"),
            primaryReturn: nil,
            recent: [],
            candidate: nil,
            justInterrupted: false,
            isDemo: false,
            structuralRevision: 1
        )
        guard let dshBody = try? SemanticPromptCodec.buildRequestBody(
            config: localCfg,
            snapshot: dshSnap,
            signal: dshSignal
        ),
        let dshBodyText = String(data: dshBody, encoding: .utf8),
        dshBodyText.contains("raw_title"),
        dshBodyText.contains("重构登录流程 — DeepSeek Harness") else {
            return false
        }

        let emptyEvidenceSignal = ContextSignal(
            timestamp: 20,
            pid: 444,
            bundleID: "com.qoder.app",
            appName: "Qoder",
            windowTitle: "",
            trigger: .activation
        )
        let emptyEvidenceSnap = ContextSnapshot(
            revision: 2,
            current: ContextTask(id: 2, title: "Qoder", sourceApp: "Qoder"),
            primaryReturn: nil,
            recent: [],
            candidate: nil,
            justInterrupted: false,
            isDemo: false,
            structuralRevision: 2
        )
        let gateWorker = SemanticWorker()
        await gateWorker.updateConfig(SemanticServiceConfig(baseURL: "http://127.0.0.1:1/v1", model: "mock", trafficMode: .unlimited), apiKey: "")
        await gateWorker.submit(snapshot: emptyEvidenceSnap, signal: emptyEvidenceSignal) { _, _ in }
        try? await Task.sleep(for: .milliseconds(500))
        let gateStats = await gateWorker.currentStats()
        guard gateStats.requestCount == 0 else {
            return false
        }

        // 6. 关闭模型时（.off）零请求不变量
        let worker = SemanticWorker()
        await worker.updateConfig(SemanticServiceConfig(trafficMode: .off), apiKey: "")
        await worker.submit(snapshot: SemanticPromptCodec.sampleTestSnapshot(), signal: nil) { _, _ in }
        let stats = await worker.currentStats()
        guard stats.requestCount == 0, stats.lastStatus == "仅本机规则" else {
            return false
        }

        return true
    }
}
