import Foundation

// MARK: - 外部打断源分类（基于事件分割理论与注意力残留研究）

/// 识别前台切换究竟是「主动推进新主线」，还是「外部打断源 / 工具微切换」。
enum InterruptionKind: String, Codable, Equatable, Sendable {
    /// 正常主线工作（写代码、写文档、做表格、设计等）
    case none
    /// macOS 系统通知中心、提醒横幅、系统弹窗（纯外部打断，绝不进入主线栈）
    case systemNotification
    /// Spotlight / Raycast / Alfred / 输入法等极短工具唤起（微切换，完全忽略）
    case launcher
    /// 语音/视频来电或会议中（强外部打断：锁死保护原主线，挂断归来立即递回线头）
    case incomingCall
    /// 飞书消息 / 微信 / Slack / 邮件等即时沟通（前 25s 视作顺手回一句，绝不轻易冲掉原主线）
    case quickChat

    var label: String {
        switch self {
        case .none: return "正常主线"
        case .systemNotification: return "系统通知"
        case .launcher: return "快捷唤起"
        case .incomingCall: return "通话/会议"
        case .quickChat: return "即时消息"
        }
    }

    /// 是否属于绝不应占据或覆盖工作主线的瞬态微打断
    var isTransientNoise: Bool {
        self == .systemNotification || self == .launcher
    }

    /// 是否需要重点保护被打断前的原主线（避免注意力残留与回程迷失）
    var protectsPriorMainline: Bool {
        self == .incomingCall || self == .quickChat || self == .systemNotification
    }
}

/// 飞书（Lark / Feishu）界面细分场景：解决 Electron 壳子标题长期显示「(12) 飞书」的刻板痛点。
enum FeishuScene: String, Codable, Equatable, Sendable {
    case chat       // 单聊/群聊消息（偏向外部消息打断，需防冲刷主线）
    case doc        // 飞书云文档 / 思维笔记（高价值深度主线）
    case base       // 多维表格 / 电子表格（高价值深度主线）
    case wiki       // 知识库（高价值主线/资料查阅）
    case meeting    // 视频会议 / 妙记 / 语音通话（强打断源）
    case approval   // 审批（短时外部打断）
    case mail       // 飞书邮箱
    case calendar   // 日历
    case task       // 任务清单
    case shell      // 仅空壳标题无具体主题（暂缓判定，绝不画一颗无意义的「飞书」空星）

    var tag: String {
        switch self {
        case .chat: return "飞书·消息"
        case .doc: return "飞书·文档"
        case .base: return "飞书·表格"
        case .wiki: return "飞书·知识库"
        case .meeting: return "飞书·会议"
        case .approval: return "飞书·审批"
        case .mail: return "飞书·邮箱"
        case .calendar: return "飞书·日历"
        case .task: return "飞书·任务"
        case .shell: return "飞书"
        }
    }
}

/// 对任意前台窗口信号的深度语义预处理结果。
struct SignalEnrichment: Equatable, Sendable {
    let cleanSubject: String
    let feishuScene: FeishuScene?
    let interruptionKind: InterruptionKind
    let shouldIgnoreAsMicroSwitch: Bool
    let shouldProtectMainline: Bool
    let sceneTag: String
}

// MARK: - 飞书界面深度优化 × 外部打断因素识别器

enum InterruptionAndFeishuAnalyzer {
    private static let launcherBundlePrefixes: [String] = [
        "com.apple.spotlight",
        "com.raycast.macos",
        "com.runningwithcrayons.alfred",
        "com.apple.inputmethod",
        "com.apple.controlcenter",
        "com.apple.dock",
        "com.apple.systemuiserver",
        "com.apple.screensaver"
    ]

    private static let launcherAppNames: Set<String> = [
        "spotlight", "聚焦", "raycast", "alfred", "控制中心", "control center"
    ]

    private static let notificationBundlePrefixes: [String] = [
        "com.apple.notificationcenterui",
        "com.apple.usernotificationcenter"
    ]

    private static let notificationAppNames: Set<String> = [
        "notification center", "通知中心", "usernotificationcenter"
    ]

    /// 系统诊断、监控与清理工具：属于短时排查/系统维护窗口，绝不应进入工作主线或被归并成任务。
    private static let systemUtilityBundlePrefixes: [String] = [
        "com.apple.activitymonitor",
        "com.apple.systempreferences",
        "com.apple.console",
        "com.apple.diskutility",
        "com.apple.systemprofiler",
        "com.apple.coreservicesuiagent",
        "com.apple.loginwindow",
        "com.apple.forcequit",
        "com.macpaw.cleanmymac",
        "com.tencent.lemon",
        "com.bjango.istatmenus"
    ]

    private static let systemUtilityAppNames: Set<String> = [
        "活动监视器", "activity monitor",
        "系统设置", "system settings",
        "系统偏好设置", "system preferences",
        "控制台", "console",
        "磁盘工具", "disk utility",
        "系统信息", "system information",
        "强制退出", "force quit",
        "腾讯柠檬清理", "cleanmymac"
    ]

    private static let quickChatBundleKeywords: [String] = [
        "tencent.xinwechat", "wechat", "weixin",
        "tinyspeck.slackmacgap", "slack",
        "dingtalk", "telegram", "discord", "whatsapp",
        "com.apple.mobilesms", "com.apple.mail"
    ]

    private static let quickChatAppNames: Set<String> = [
        "微信", "wechat", "slack", "钉钉", "telegram", "discord", "信息", "messages", "企业微信"
    ]

    private static let callKeywords: [String] = [
        "语音通话", "视频通话", "视频会议", "通话中", "正在呼叫", "来电",
        "feishu meeting", "lark meeting", "zoom meeting", "facetime",
        "huddle", "in a call", "incoming call", "会议中"
    ]

    private static let feishuBundleKeywords: [String] = [
        "lark", "feishu", "bytedance.lark"
    ]

    private static let feishuAppNames: Set<String> = [
        "飞书", "lark", "feishu", "飞书会议"
    ]

    /// 飞书左侧导航栏与顶栏高频固定噪声词（绝不能把这些当成用户正在做的事！）
    private static let feishuChromeNoise: Set<String> = [
        "飞书", "lark", "feishu",
        "消息", "云文档", "云空间", "工作台", "日历", "通讯录", "邮件", "邮箱",
        "妙记", "任务", "审批", "视频会议", "会议", "知识库", "文档", "多维表格",
        "搜索", "搜索...", "全部", "未读", "置顶", "@我", "群组", "单聊", "机器人",
        "更多", "新建", "设置", "首页", "主页", "最近访问", "收藏", "通知",
        "messages", "docs", "workspace", "calendar", "contacts", "mail", "minutes",
        "tasks", "meetings", "wiki", "search", "all", "unread", "pinned", "home"
    ]

    private static let feishuSuffixes: [String] = [
        " - 飞书云文档", " - 飞书多维表格", " - 飞书知识库", " - 飞书电子表格",
        " - 飞书幻灯片", " - 飞书妙记", " - 飞书会议", " - 飞书日历",
        " - 飞书审批", " - 飞书邮箱", " - 飞书任务", " - 飞书",
        " — 飞书", " · 飞书",
        " - Lark Docs", " - Lark Base", " - Lark Wiki", " - Lark",
        " - Feishu Docs", " - Feishu"
    ]

    static func isFeishuApp(bundleID: String?, appName: String, webHostHint: String = "") -> Bool {
        let lowerBundle = (bundleID ?? "").lowercased()
        let lowerName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let lowerHost = webHostHint.lowercased()
        if feishuAppNames.contains(lowerName) { return true }
        if feishuBundleKeywords.contains(where: { lowerBundle.contains($0) }) { return true }
        if lowerHost.contains("feishu.cn") || lowerHost.contains("larkoffice.com") || lowerHost.contains("larksuite.com") {
            return true
        }
        return false
    }

    /// 剥离令人焦虑的未读数字角标（如 `(12) `、`（99+）`、`[3条未读] `、`• `）。
    static func stripUnreadBadges(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            #"^(?:\(\d+\+?\)|（\d+\+?）|\[\d+\+?(?:条未读|条新消息|未读)?\]|【\d+\+?(?:条未读|未读)?】)\s*"#,
            #"^[•●🔴🔔]\s*"#
        ]
        var changed = true
        while changed {
            changed = false
            for pat in patterns {
                if let range = s.range(of: pat, options: .regularExpression) {
                    s = String(s[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    changed = true
                }
            }
        }
        return s
    }

    /// 核心入口：同时完成外部打断源识别 + 飞书界面深度提纯。
    static func analyze(
        bundleID: String?,
        appName: String,
        windowTitle: String,
        section: String = "",
        documentHint: String = "",
        webHostHint: String = "",
        clues: [String] = []
    ) -> SignalEnrichment {
        let lowerBundle = (bundleID ?? "").lowercased()
        let lowerApp = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // 1. 系统通知中心与快捷启动器：纯瞬态微打断，绝不污染主线
        if notificationBundlePrefixes.contains(where: { lowerBundle.hasPrefix($0) }) || notificationAppNames.contains(lowerApp) {
            return SignalEnrichment(
                cleanSubject: "",
                feishuScene: nil,
                interruptionKind: .systemNotification,
                shouldIgnoreAsMicroSwitch: true,
                shouldProtectMainline: true,
                sceneTag: "系统通知"
            )
        }
        if launcherBundlePrefixes.contains(where: { lowerBundle.hasPrefix($0) }) || launcherAppNames.contains(lowerApp) {
            return SignalEnrichment(
                cleanSubject: "",
                feishuScene: nil,
                interruptionKind: .launcher,
                shouldIgnoreAsMicroSwitch: true,
                shouldProtectMainline: false,
                sceneTag: "快捷唤起"
            )
        }

        let cleanedTitle = stripUnreadBadges(windowTitle)

        // 1.5 系统诊断工具与系统资源告警（如「活动监视器」「内存占用高」）：静默跳过并保护原主线
        if systemUtilityBundlePrefixes.contains(where: { lowerBundle.hasPrefix($0) })
            || systemUtilityAppNames.contains(lowerApp)
            || ContextEventSource.isSystemAlertNoise(cleanedTitle) {
            return SignalEnrichment(
                cleanSubject: "",
                feishuScene: nil,
                interruptionKind: .systemNotification,
                shouldIgnoreAsMicroSwitch: true,
                shouldProtectMainline: true,
                sceneTag: "系统诊断/告警"
            )
        }

        let combinedLower = ([cleanedTitle, section, documentHint, webHostHint] + clues)
            .joined(separator: " ")
            .lowercased()

        // 2. 飞书（客户端 + 网页端）深度场景与主题提取
        if isFeishuApp(bundleID: bundleID, appName: appName, webHostHint: webHostHint) {
            return analyzeFeishu(
                rawTitle: cleanedTitle,
                section: stripUnreadBadges(section),
                documentHint: documentHint,
                webHostHint: webHostHint,
                clues: clues.map(stripUnreadBadges),
                combinedLower: combinedLower
            )
        }

        // 3. 通话/视频会议外部强打断识别
        if lowerBundle.contains("facetime") || lowerBundle.contains("zoom.us") || lowerBundle.contains("tencent.meeting")
            || callKeywords.contains(where: { combinedLower.contains($0) }) {
            let subject = cleanedTitle.isEmpty ? appName : cleanedTitle
            return SignalEnrichment(
                cleanSubject: subject,
                feishuScene: nil,
                interruptionKind: .incomingCall,
                shouldIgnoreAsMicroSwitch: false,
                shouldProtectMainline: true,
                sceneTag: "通话/会议"
            )
        }

        // 4. 即时沟通（微信 / Slack / 邮件等）：标记为 quickChat，保护被消息拉走的原主线
        let isQuickChat = quickChatAppNames.contains(lowerApp)
            || quickChatBundleKeywords.contains(where: { lowerBundle.contains($0) })
        if isQuickChat {
            let candidate = firstMeaningful(
                [cleanedTitle, stripUnreadBadges(section)] + clues.map(stripUnreadBadges),
                ignoring: Set([lowerApp, "微信", "wechat", "slack", "messages", "信息", "搜索", "聊天"])
            )
            return SignalEnrichment(
                cleanSubject: candidate,
                feishuScene: nil,
                interruptionKind: .quickChat,
                shouldIgnoreAsMicroSwitch: candidate.isEmpty && cleanedTitle.lowercased() == lowerApp,
                shouldProtectMainline: true,
                sceneTag: "即时消息"
            )
        }

        return SignalEnrichment(
            cleanSubject: cleanedTitle,
            feishuScene: nil,
            interruptionKind: .none,
            shouldIgnoreAsMicroSwitch: false,
            shouldProtectMainline: false,
            sceneTag: ""
        )
    }

    private static func analyzeFeishu(
        rawTitle: String,
        section: String,
        documentHint: String,
        webHostHint: String,
        clues: [String],
        combinedLower: String
    ) -> SignalEnrichment {
        // 先判飞书子场景
        let scene: FeishuScene
        if callKeywords.contains(where: { combinedLower.contains($0) }) || combinedLower.contains("飞书会议") || combinedLower.contains("妙记") {
            scene = .meeting
        } else if combinedLower.contains("多维表格") || combinedLower.contains("电子表格") || combinedLower.contains("/base/") || combinedLower.contains("/sheets/") || combinedLower.contains("lark base") {
            scene = .base
        } else if combinedLower.contains("知识库") || combinedLower.contains("/wiki/") || combinedLower.contains("lark wiki") {
            scene = .wiki
        } else if combinedLower.contains("云文档") || combinedLower.contains("/docx/") || combinedLower.contains("/docs/") || combinedLower.contains("lark docs") {
            scene = .doc
        } else if combinedLower.contains("审批") || combinedLower.contains("approval") {
            scene = .approval
        } else if combinedLower.contains("日历") || combinedLower.contains("calendar") {
            scene = .calendar
        } else if combinedLower.contains("邮箱") || combinedLower.contains("邮件") || combinedLower.contains("/mail") {
            scene = .mail
        } else if combinedLower.contains("任务") || combinedLower.contains("/task") {
            scene = .task
        } else {
            scene = .chat
        }

        // 剥离飞书固定后缀
        var titleBody = rawTitle
        for suffix in feishuSuffixes {
            if titleBody.lowercased().hasSuffix(suffix.lowercased()) {
                titleBody = String(titleBody.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }

        // 依次从清洗后标题、section、clues、documentHint 挑出真正干活的对象，彻底过滤「消息/云文档/搜索」壳子词
        let candidates = [titleBody, section] + clues + [documentHint]
        let subject = firstMeaningful(candidates, ignoring: feishuChromeNoise)

        if subject.isEmpty {
            // 空壳飞书窗口（如刚切过来还在首页或仅露出「(3) 飞书」），静默观察不画无意义空星
            let isCall = (scene == .meeting)
            return SignalEnrichment(
                cleanSubject: isCall ? "飞书会议" : "",
                feishuScene: isCall ? .meeting : .shell,
                interruptionKind: isCall ? .incomingCall : .quickChat,
                shouldIgnoreAsMicroSwitch: !isCall,
                shouldProtectMainline: true,
                sceneTag: isCall ? FeishuScene.meeting.tag : FeishuScene.shell.tag
            )
        }

        let interruption: InterruptionKind
        switch scene {
        case .meeting:
            interruption = .incomingCall
        case .chat, .approval, .mail:
            interruption = .quickChat
        case .doc, .base, .wiki, .calendar, .task, .shell:
            interruption = .none
        }

        return SignalEnrichment(
            cleanSubject: subject,
            feishuScene: scene,
            interruptionKind: interruption,
            shouldIgnoreAsMicroSwitch: false,
            shouldProtectMainline: interruption.protectsPriorMainline,
            sceneTag: scene.tag
        )
    }

    private static func firstMeaningful(_ items: [String], ignoring noise: Set<String>) -> String {
        for raw in items {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2 else { continue }
            let lower = trimmed.lowercased()
            if noise.contains(lower) { continue }
            // 跳过纯数字/未读计数
            if trimmed.allSatisfy({ $0.isNumber || $0 == "+" || $0 == "条" }) { continue }
            return trimmed
        }
        return ""
    }

    // MARK: - 注意力心理学节奏与愉悦微时刻（EST 断点 × 注意力残留 × MFG 联想启动 × Peak-End 正反馈）

    enum AttentionCadence {
        /// 确认新主线前的渐进缓冲（毫秒）：
        /// - 回到被打断的原主线 / 结束通话：650ms 快速联想启动，缩短 Resumption Lag；
        /// - 即时消息（飞书单聊/微信）：额外延迟至 2200ms，顺手回一句「好的」切走时星轨零打扰；
        /// - 主动切换新主线：1050ms 舒缓沉淀，尊重事件分割粗断点。
        static func revealDelayMilliseconds(
            interruption: InterruptionKind,
            isResumed: Bool,
            returnedFromInterruption: Bool
        ) -> Int {
            if isResumed || returnedFromInterruption {
                return 650
            }
            if interruption == .quickChat {
                return 2200
            }
            return 1050
        }

        /// 生成带情绪温度与正向闭环（愉悦微时刻）的手绘星轨旁白：
        /// 不再只在「你走神/歪头」时才开口——当你成功接回被打断的主线时，墨咕轻轻给一句正向肯定！
        static func orbitAside(
            awayReturnSeconds: Double?,
            interruptedBy: InterruptionKind,
            isResumed: Bool,
            revision: Int
        ) -> String? {
            if let away = awayReturnSeconds, away >= 60 {
                return away >= 900 ? "坐返低啦？" : "返嚟啦？"
            }
            if isResumed {
                let positive = ["接返啦", "就咁，继续", "冇甩线"]
                return positive[abs(revision) % positive.count]
            }
            switch interruptedBy {
            case .incomingCall:
                return "通完话接返"
            case .quickChat:
                return "回完消息记返"
            case .systemNotification:
                return "俾通知打断咗"
            case .none, .launcher:
                return nil
            }
        }

        /// 收拢态小灰猫原漫画对话框文案（天然两行，绝不机械折词）：
        /// 结合 Sophie Leroy「Ready-to-Resume」锚点理论，用极简外化线头释放工作记忆压力。
        static func foldedPastBubble(
            shortTitle: String,
            waitingSeconds: Double,
            interruptedBy: InterruptionKind
        ) -> String {
            if waitingSeconds >= 300 {
                return "慢慢嚟\n\(shortTitle)"
            }
            if waitingSeconds >= 120 {
                return "还记得吗\n\(shortTitle)"
            }
            if interruptedBy == .incomingCall {
                return "通话前做到\n\(shortTitle)"
            }
            if interruptedBy == .quickChat || interruptedBy == .systemNotification {
                return "回完记得\n\(shortTitle)"
            }
            return "↩ 刚才\n\(shortTitle)"
        }
    }

    // MARK: - 离线确定性自检

    static func check() -> Bool {
        // 1. 剥离未读角标
        guard stripUnreadBadges("(12) 飞书") == "飞书",
              stripUnreadBadges("（99+）产品评审群") == "产品评审群",
              stripUnreadBadges("[3条未读] 审批中心") == "审批中心",
              stripUnreadBadges("• 确认付款条款") == "确认付款条款" else {
            return false
        }

        // 2. 飞书空壳窗口 + 线索提取（从 clues 里准确捞出真实群名，跳过导航噪声）
        let feishuChat = analyze(
            bundleID: "com.electron.lark",
            appName: "飞书",
            windowTitle: "(18) 飞书",
            section: "消息",
            clues: ["全部", "青屿合同评审群", "搜索"]
        )
        guard feishuChat.feishuScene == .chat,
              feishuChat.cleanSubject == "青屿合同评审群",
              feishuChat.interruptionKind == .quickChat,
              feishuChat.shouldProtectMainline,
              !feishuChat.shouldIgnoreAsMicroSwitch else {
            return false
        }

        // 3. 飞书纯空壳无真实主题时静默跳过，不画无意义「飞书」星
        let feishuShell = analyze(
            bundleID: "com.electron.lark",
            appName: "飞书",
            windowTitle: "(5) 飞书",
            section: "消息",
            clues: ["云文档", "未读", "搜索"]
        )
        guard feishuShell.feishuScene == .shell,
              feishuShell.shouldIgnoreAsMicroSwitch else {
            return false
        }

        // 4. 飞书云文档识别为深度主线（非外部打断）
        let feishuDoc = analyze(
            bundleID: "com.electron.lark",
            appName: "飞书",
            windowTitle: "2026 Q4 上线灰度清单 - 飞书云文档"
        )
        guard feishuDoc.feishuScene == .doc,
              feishuDoc.cleanSubject == "2026 Q4 上线灰度清单",
              feishuDoc.interruptionKind == .none,
              !feishuDoc.shouldIgnoreAsMicroSwitch else {
            return false
        }

        // 5. 飞书/系统视频会议与通知中心识别
        let call = analyze(
            bundleID: "com.electron.lark",
            appName: "飞书",
            windowTitle: "视频会议 - 飞书"
        )
        let notif = analyze(
            bundleID: "com.apple.notificationcenterui",
            appName: "通知中心",
            windowTitle: "新消息"
        )
        let raycast = analyze(
            bundleID: "com.raycast.macos",
            appName: "Raycast",
            windowTitle: ""
        )
        guard call.interruptionKind == .incomingCall && call.shouldProtectMainline,
              notif.interruptionKind == .systemNotification && notif.shouldIgnoreAsMicroSwitch,
              raycast.interruptionKind == .launcher && raycast.shouldIgnoreAsMicroSwitch else {
            return false
        }

        // 5.5 V2.3.1 系统诊断工具与「内存占用高」资源告警过滤
        let activityMon = analyze(
            bundleID: "com.apple.ActivityMonitor",
            appName: "活动监视器",
            windowTitle: ""
        )
        let memAlert = analyze(
            bundleID: "com.apple.coreservicesuiagent",
            appName: "系统弹窗",
            windowTitle: "内存占用高"
        )
        let normalMemDev = analyze(
            bundleID: "com.apple.dt.Xcode",
            appName: "Xcode",
            windowTitle: "优化内存分配策略.swift"
        )
        guard activityMon.shouldIgnoreAsMicroSwitch && activityMon.shouldProtectMainline,
              memAlert.shouldIgnoreAsMicroSwitch && memAlert.shouldProtectMainline,
              !normalMemDev.shouldIgnoreAsMicroSwitch && normalMemDev.interruptionKind == .none else {
            return false
        }

        // 6. 注意力节奏与正向愉悦微时刻
        guard AttentionCadence.revealDelayMilliseconds(interruption: .none, isResumed: true, returnedFromInterruption: false) <
              AttentionCadence.revealDelayMilliseconds(interruption: .none, isResumed: false, returnedFromInterruption: false),
              AttentionCadence.revealDelayMilliseconds(interruption: .quickChat, isResumed: false, returnedFromInterruption: false) >= 2000,
              AttentionCadence.orbitAside(awayReturnSeconds: 180, interruptedBy: .none, isResumed: false, revision: 0) == "返嚟啦？",
              AttentionCadence.orbitAside(awayReturnSeconds: nil, interruptedBy: .none, isResumed: true, revision: 0) == "接返啦",
              AttentionCadence.foldedPastBubble(shortTitle: "青屿付款", waitingSeconds: 15, interruptedBy: .quickChat) == "回完记得\n青屿付款" else {
            return false
        }

        return true
    }
}
