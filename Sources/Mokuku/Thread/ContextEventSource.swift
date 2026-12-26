import AppKit
import ApplicationServices
import Foundation

/// 后台 AX 采集线程向状态机投递的标准化上下文信号。
struct ContextSignal: Equatable, Sendable {
    enum Trigger: String, Sendable {
        case activation
        case axWindow
        case axTitle
        case axFocus
        case heartbeat
    }

    let timestamp: Double
    let pid: pid_t
    let bundleID: String?
    let appName: String
    let windowTitle: String
    let section: String
    let documentHint: String
    let webHostHint: String
    let clues: [String]
    let focusedRole: String
    let isEdited: Bool
    let isTransientDialog: Bool
    let isSensitive: Bool
    let trigger: Trigger

    init(
        timestamp: Double = 0,
        pid: pid_t = 0,
        bundleID: String? = nil,
        appName: String = "",
        windowTitle: String = "",
        section: String = "",
        documentHint: String = "",
        webHostHint: String = "",
        clues: [String] = [],
        focusedRole: String = "",
        isEdited: Bool = false,
        isTransientDialog: Bool = false,
        isSensitive: Bool = false,
        trigger: Trigger = .heartbeat
    ) {
        self.timestamp = timestamp
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.windowTitle = windowTitle
        self.section = section
        self.documentHint = documentHint
        self.webHostHint = webHostHint
        self.clues = clues
        self.focusedRole = focusedRole
        self.isEdited = isEdited
        self.isTransientDialog = isTransientDialog
        self.isSensitive = isSensitive
        self.trigger = trigger
    }
}

/// 独立后台线程 CFRunLoop 驱动的 AXObserver 事件源：
/// - 所有 AXObserver 注册/卸载与 AX 属性读取均在专用线程执行，绝不阻塞主线程或与 NSWorkspace 死锁；
/// - 对高频 `axTitle`/`axFocus` 回调执行 150ms 合并防抖，`activation` 立即采样；
/// - 统一内置敏感应用、敏感字段/无痕模式、暂态弹窗与文档路径脱敏过滤。
final class ContextEventSource: @unchecked Sendable {
    static let workerThreadName = "com.kojyufu.mokuku.ax-observer"
    private static let axTimeoutSeconds: Float = 0.08
    private static let debounceInterval: CFTimeInterval = 0.15

    private static let sensitiveAppKeywords: [String] = [
        "1password",
        "agilebits.onepassword",
        "bitwarden",
        "keepass",
        "macpass",
        "strongbox",
        "enpass",
        "dashlane",
        "lastpass",
        "nordpass",
        "com.apple.passwords",
        "apple passwords",
        "com.apple.keychainaccess",
        "keychain",
        "钥匙串",
        "密码管理"
    ]

    private static let sensitiveAppExactNames: Set<String> = [
        "passwords",
        "密码"
    ]

    private static let maxAncestorHops = 4
    private static let maxWindowShallowChildren = 8
    private static let maxToolbarChildren = 8
    private static let maxToolbarClues = 2
    private static let maxSubProbeBudget = 8
    private static let maxClueCount = 4
    private static let maxClueLength = 48

    private static let sensitiveContentKeywords: [String] = [
        "password",
        "passcode",
        "credential",
        "token",
        "密码",
        "口令",
        "验证码",
        "1password",
        "bitwarden",
        "keepass",
        "keychain",
        "钥匙串",
        "密码管理",
        "private browsing",
        "incognito",
        "inprivate",
        "无痕浏览",
        "隐私浏览"
    ]

    private static let transientWindowRoles: Set<String> = [
        "AXSheet",
        "AXDialog",
        "AXSystemDialog",
        "AXPopover",
        "AXFloatingWindow"
    ]

    private static let transientExactTitles: Set<String> = [
        "导出",
        "打印",
        "打开",
        "存储",
        "保存",
        "save",
        "open",
        "print",
        "export"
    ]

    private static let safeSectionRoles: Set<String> = [
        "AXTab",
        "AXRadioButton",
        "AXRow"
    ]

    /// 系统资源告警/诊断提示词（绝不能作为用户正在推进的任务主线或记忆锚点）。
    static let systemAlertNoiseKeywords: [String] = [
        "内存占用高",
        "高内存占用",
        "内存压力",
        "内存不足",
        "用尽应用程序内存",
        "应用程序内存",
        "cpu 占用过高",
        "cpu占用过高",
        "磁盘空间不足",
        "磁盘已满",
        "电量不足",
        "电池电量低",
        "强制退出应用程序",
        "memory pressure",
        "high memory usage",
        "out of application memory",
        "low disk space",
        "force quit applications"
    ]

    private static let safeDescriptionRoles: Set<String> = [
        "AXTab",
        "AXRadioButton",
        "AXRow",
        "AXButton",
        "AXMenuItem",
        "AXCell",
        "AXHeading",
        "AXPopUpButton",
        "AXStaticText"
    ]

    private static let safeToolbarClueRoles: Set<String> = [
        "AXHeading",
        "AXStaticText",
        "AXPopUpButton"
    ]

    private static let safeContainerRoles: Set<String> = [
        "AXTabGroup",
        "AXOutline",
        "AXList",
        "AXTable"
    ]

    private static let safeFocusedRoles: Set<String> = [
        "AXTextArea",
        "AXTextField",
        "AXComboBox",
        "AXWebArea",
        "AXOutline",
        "AXTab",
        "AXTabGroup",
        "AXGroup",
        "AXList",
        "AXTable",
        "AXRow",
        "AXRadioButton",
        "AXButton",
        "AXScrollArea",
        "AXSplitGroup",
        "AXWindow",
        "AXStaticText",
        "AXHeading",
        "AXMenuItem",
        "AXPopUpButton"
    ]

    private static let genericDirectoryNames: Set<String> = [
        "desktop",
        "documents",
        "docs",
        "downloads",
        "tmp",
        "temp",
        "users",
        "home",
        "var",
        "private",
        "library",
        "public",
        "shared",
        "applications",
        "volumes",
        "system",
        "icloud",
        "mobile documents",
        "com~apple~clouddocs",
        "~",
        ".",
        ".."
    ]

    private static let dirtyPathKeywords: [String] = [
        "token",
        "secret",
        "password",
        "passcode",
        "credential",
        "auth",
        "session",
        "bearer",
        "apikey",
        "api_key",
        "api-key",
        "oauth",
        "jwt"
    ]

    private let lifecycleLock = NSLock()
    private var activeSession: WorkerSession?

    init() {}

    deinit {
        stop()
    }

    func start(titlesEnabled: Bool, onSignal: @escaping @Sendable (ContextSignal) -> Void) {
        let existing: WorkerSession? = lifecycleLock.withLock {
            if let session = activeSession, !session.isStopped {
                return session
            }
            let session = WorkerSession(titlesEnabled: titlesEnabled, onSignal: onSignal)
            activeSession = session
            session.launch()
            return nil
        }

        if let existing {
            existing.updateConfig(titlesEnabled: titlesEnabled, onSignal: onSignal)
        }
    }

    func setTitlesEnabled(_ enabled: Bool) {
        let session = lifecycleLock.withLock { activeSession }
        session?.setTitlesEnabled(enabled)
    }

    func setTargetApp(pid: pid_t, bundleID: String?, appName: String) {
        let session = lifecycleLock.withLock { activeSession }
        session?.setTargetApp(pid: pid, bundleID: bundleID, appName: appName)
    }

    func sampleNow(pid: pid_t, bundleID: String?, appName: String, trigger: ContextSignal.Trigger) {
        let session = lifecycleLock.withLock { activeSession }
        session?.sampleNow(pid: pid, bundleID: bundleID, appName: appName, trigger: trigger)
    }

    func stop() {
        let session: WorkerSession? = lifecycleLock.withLock {
            let current = activeSession
            activeSession = nil
            return current
        }
        session?.stop()
    }

    // MARK: - 安全、暂态与文档路径脱敏规则

    static func isSensitiveApp(bundleID: String?, appName: String) -> Bool {
        let cleanName = appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if sensitiveAppExactNames.contains(cleanName) {
            return true
        }
        let identity = "\(bundleID ?? "") \(appName)".lowercased()
        return sensitiveAppKeywords.contains { identity.contains($0) }
    }

    static func isSensitiveText(_ text: String) -> Bool {
        let lower = text.lowercased()
        guard !lower.isEmpty else { return false }
        if sensitiveContentKeywords.contains(where: { lower.contains($0) }) {
            return true
        }
        if lower.range(of: #"(?<![a-z])(?:otp|totp)(?![a-z])"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    static func isSensitiveContent(role: String, subrole: String, title: String, section: String) -> Bool {
        if role == "AXSecureTextField" || subrole == "AXSecureTextField" {
            return true
        }
        return isSensitiveText("\(title) \(section)")
    }

    static func isSystemAlertNoise(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return systemAlertNoiseKeywords.contains { lower.contains($0) }
    }

    static func safeFocusedRole(for rawRole: String) -> String {
        safeFocusedRoles.contains(rawRole) ? rawRole : ""
    }

    static func normalizeClues(_ raw: [String], excluding: [String]) -> [String] {
        let normalizedExclusions: [String] = excluding.compactMap { item in
            let cleaned = stripControlAndCollapseSpaces(item).lowercased()
            return cleaned.isEmpty ? nil : cleaned
        }

        var seenLower: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(maxClueCount)

        for candidate in raw {
            let cleaned = stripControlAndCollapseSpaces(candidate)
            let clipped = String(cleaned.prefix(maxClueLength)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard clipped.count >= 2 else { continue }
            guard clipped.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else {
                continue
            }

            let lower = clipped.lowercased()
            if normalizedExclusions.contains(where: { $0 == lower || $0.contains(lower) }) {
                continue
            }
            if seenLower.contains(lower) {
                continue
            }

            seenLower.insert(lower)
            result.append(clipped)
            if result.count >= maxClueCount {
                break
            }
        }

        return result
    }

    /// 统一完成文档/URL/线索脱敏与全量敏感熔断，供后台采集线程与离线单测共用。
    static func buildSignal(
        timestamp: Double,
        pid: pid_t,
        bundleID: String?,
        appName: String,
        windowRole: String = "",
        windowSubrole: String = "",
        focusRole: String = "",
        focusSubrole: String = "",
        rawTitle: String = "",
        rawSection: String = "",
        rawDocument: String = "",
        rawWebURL: String = "",
        rawClues: [String] = [],
        isEdited: Bool = false,
        trigger: ContextSignal.Trigger = .heartbeat
    ) -> ContextSignal {
        if isSensitiveApp(bundleID: bundleID, appName: appName) {
            return ContextSignal(
                timestamp: timestamp,
                pid: pid,
                bundleID: bundleID,
                appName: appName,
                isSensitive: true,
                trigger: trigger
            )
        }

        let sanitizedDoc = sanitizeDocumentHint(rawDocument)
        let webHostHint: String
        if !rawWebURL.isEmpty {
            webHostHint = sanitizeWebURLString(rawWebURL)
        } else {
            let lowerDoc = rawDocument.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lowerDoc.hasPrefix("https://") || lowerDoc.hasPrefix("http://") {
                webHostHint = sanitizeWebURLString(rawDocument)
            } else {
                webHostHint = ""
            }
        }

        var candidateClues = rawClues
        // 若文档线索携带“父目录/文件名”项目结构，也作为高价值线索补充进 clues（会被 normalizeClues 自动去重）。
        if sanitizedDoc.contains("/"),
           !rawDocument.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http") {
            candidateClues.append(sanitizedDoc)
        }

        let effectiveSection = isSystemAlertNoise(rawSection) ? "" : rawSection
        let normalizedClues = normalizeClues(
            candidateClues.filter { !isSystemAlertNoise($0) },
            excluding: [rawTitle, effectiveSection]
        )

        let sensitive =
            isSensitiveContent(role: focusRole, subrole: focusSubrole, title: rawTitle, section: rawSection) ||
            isSensitiveContent(role: windowRole, subrole: windowSubrole, title: rawDocument, section: sanitizedDoc) ||
            isSensitiveText(rawWebURL) ||
            isSensitiveText(webHostHint) ||
            rawClues.contains(where: isSensitiveText) ||
            normalizedClues.contains(where: isSensitiveText)

        if sensitive {
            return ContextSignal(
                timestamp: timestamp,
                pid: pid,
                bundleID: bundleID,
                appName: appName,
                windowTitle: "",
                section: "",
                documentHint: "",
                webHostHint: "",
                clues: [],
                focusedRole: "",
                isEdited: false,
                isTransientDialog: false,
                isSensitive: true,
                trigger: trigger
            )
        }

        let transient = isTransientDialog(
            windowRole: windowRole,
            windowSubrole: windowSubrole,
            title: rawTitle
        )

        return ContextSignal(
            timestamp: timestamp,
            pid: pid,
            bundleID: bundleID,
            appName: appName,
            windowTitle: rawTitle,
            section: effectiveSection,
            documentHint: sanitizedDoc,
            webHostHint: webHostHint,
            clues: normalizedClues,
            focusedRole: safeFocusedRole(for: focusRole),
            isEdited: isEdited,
            isTransientDialog: transient,
            isSensitive: false,
            trigger: trigger
        )
    }

    static func isTransientDialog(windowRole: String, windowSubrole: String, title: String) -> Bool {
        if transientWindowRoles.contains(windowRole) || transientWindowRoles.contains(windowSubrole) {
            return true
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        if isSystemAlertNoise(trimmed) {
            return true
        }
        return transientExactTitles.contains(trimmed)
    }

    static func sanitizeDocumentHint(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let lower = trimmed.lowercased()
        if lower.hasPrefix("file://") {
            return sanitizeFileURLString(trimmed)
        }
        if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            return sanitizeWebURLString(trimmed)
        }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") {
            return sanitizeFilePath(trimmed)
        }
        return ""
    }

    private static func sanitizeFileURLString(_ raw: String) -> String {
        if let url = URL(string: raw), url.isFileURL {
            return sanitizeFilePath(url.path)
        }
        var remainder = String(raw.dropFirst("file://".count))
        if let cut = remainder.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            remainder = String(remainder[..<cut])
        }
        if remainder.lowercased().hasPrefix("localhost/") {
            remainder = String(remainder.dropFirst("localhost".count))
        }
        let decoded = remainder.removingPercentEncoding ?? remainder
        return sanitizeFilePath(decoded)
    }

    private static func sanitizeFilePath(_ path: String) -> String {
        var cleanPath = path
        if let cut = cleanPath.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            cleanPath = String(cleanPath[..<cut])
        }
        let last = (cleanPath as NSString).lastPathComponent
        guard !last.isEmpty, last != "/", last != ".", last != ".." else { return "" }
        let stem = (last as NSString).deletingPathExtension
        let fileCandidate = cleanHintText(stem.isEmpty ? last : stem)
        guard !fileCandidate.isEmpty else { return "" }

        let components = cleanPath.split(separator: "/").map(String.init)
        guard components.count >= 2 else { return fileCandidate }

        let parentIndex = components.count - 2
        let rawParent = components[parentIndex]
        // 绝不泄露 /Users/<username> 或 /home/<username> 中的用户名目录。
        if parentIndex >= 1 {
            let grandParent = components[parentIndex - 1].lowercased()
            if grandParent == "users" || grandParent == "home" {
                return fileCandidate
            }
        }

        let parent = cleanHintText(rawParent)
        let parentLower = parent.lowercased()
        guard parent.count >= 2,
              !parent.hasPrefix("."),
              !genericDirectoryNames.contains(parentLower),
              parentLower != fileCandidate.lowercased(),
              isCleanPathSegment(parent),
              !isSensitiveText(parent) else {
            return fileCandidate
        }

        return cleanHintText("\(parent)/\(fileCandidate)")
    }

    static func sanitizeWebURLString(_ raw: String) -> String {
        if let components = URLComponents(string: raw),
           let rawHost = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawHost.isEmpty {
            let host = cleanHintText(rawHost.lowercased())
            guard !host.isEmpty else { return "" }
            let rawPath = components.path
            return combineHostAndFirstCleanSegment(host: host, rawPath: rawPath)
        }

        // URLComponents 无法解析（例如含未编码字符）时仍彻底剥离 userinfo、query 与 hash。
        guard let schemeRange = raw.range(of: "://") else { return "" }
        var rest = String(raw[schemeRange.upperBound...])
        if let cut = rest.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            rest = String(rest[..<cut])
        }
        let authority: String
        let rawPath: String
        if let slash = rest.firstIndex(of: "/") {
            authority = String(rest[..<slash])
            rawPath = String(rest[slash...])
        } else {
            authority = rest
            rawPath = ""
        }
        let hostWithPort: String
        if let at = authority.lastIndex(of: "@") {
            hostWithPort = String(authority[authority.index(after: at)...])
        } else {
            hostWithPort = authority
        }
        let hostOnly: String
        if let colon = hostWithPort.firstIndex(of: ":") {
            hostOnly = String(hostWithPort[..<colon])
        } else {
            hostOnly = hostWithPort
        }
        let host = cleanHintText(hostOnly.lowercased())
        guard !host.isEmpty else { return "" }
        return combineHostAndFirstCleanSegment(host: host, rawPath: rawPath)
    }

    private static func combineHostAndFirstCleanSegment(host: String, rawPath: String) -> String {
        let segments = rawPath.split(separator: "/").map(String.init)
        guard let firstRaw = segments.first else { return host }
        var segment = firstRaw
        if let semicolon = segment.firstIndex(of: ";") {
            segment = String(segment[..<semicolon])
        }
        segment = (segment.removingPercentEncoding ?? segment)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        segment = cleanHintText(segment)
        guard isCleanPathSegment(segment) else { return host }
        return "\(host)/\(segment)"
    }

    private static func isCleanPathSegment(_ segment: String) -> Bool {
        guard !segment.isEmpty, segment.count <= 32 else { return false }
        if segment.contains("=") || segment.contains("@") || segment.contains("&") || segment.contains(":") {
            return false
        }
        let lower = segment.lowercased()
        if dirtyPathKeywords.contains(where: { lower.contains($0) }) {
            return false
        }
        // 过滤 UUID 或长随机十六进制/令牌段。
        if isLikelyOpaqueToken(lower) {
            return false
        }
        return true
    }

    private static func isLikelyOpaqueToken(_ lower: String) -> Bool {
        let uuidPattern = #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#
        if lower.range(of: uuidPattern, options: .regularExpression) != nil {
            return true
        }
        let hexChars = CharacterSet(charactersIn: "0123456789abcdef-_")
        if lower.count >= 16,
           lower.unicodeScalars.allSatisfy({ hexChars.contains($0) }),
           lower.contains(where: \.isNumber) {
            return true
        }
        if lower.count >= 24,
           lower.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }),
           lower.filter(\.isNumber).count >= 6 {
            return true
        }
        return false
    }

    private static func stripControlAndCollapseSpaces(_ raw: String) -> String {
        let normalizedScalars = raw.unicodeScalars.compactMap { scalar -> UnicodeScalar? in
            if scalar == "\t" || scalar == "\n" || scalar == "\r" {
                return " "
            }
            if scalar.properties.generalCategory == .format ||
               scalar.properties.generalCategory == .control {
                return nil
            }
            return scalar
        }
        return String(String.UnicodeScalarView(normalizedScalars))
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanHintText(_ raw: String) -> String {
        String(stripControlAndCollapseSpaces(raw).prefix(80))
    }

    // MARK: - 独立 CFRunLoop 后台会话

    fileprivate final class WorkerSession: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var onSignal: (@Sendable (ContextSignal) -> Void)?
        private var runLoop: CFRunLoop?
        private var wakeupSource: CFRunLoopSource?
        private var queuedWork: [@Sendable () -> Void] = []

        // 以下状态仅在专用后台线程访问，无锁竞争。
        private var titlesEnabled: Bool
        private var currentPID: pid_t = 0
        private var currentBundleID: String?
        private var currentAppName: String = ""
        private var observer: AXObserver?
        private var observedAppElement: AXUIElement?
        private var observedWindowElement: AXUIElement?
        private var debounceTimer: CFRunLoopTimer?
        private var pendingDebounceTrigger: ContextSignal.Trigger?

        init(titlesEnabled: Bool, onSignal: @escaping @Sendable (ContextSignal) -> Void) {
            self.titlesEnabled = titlesEnabled
            self.onSignal = onSignal
        }

        var isStopped: Bool {
            lock.withLock { stopped }
        }

        func launch() {
            let thread = Thread { [self] in
                self.run()
            }
            thread.name = ContextEventSource.workerThreadName
            thread.qualityOfService = .utility
            thread.start()
        }

        func updateConfig(titlesEnabled: Bool, onSignal: @escaping @Sendable (ContextSignal) -> Void) {
            lock.withLock {
                guard !stopped else { return }
                self.onSignal = onSignal
            }
            setTitlesEnabled(titlesEnabled)
        }

        func setTitlesEnabled(_ enabled: Bool) {
            enqueue { [self] in
                self.applyTitlesEnabledOnWorker(enabled)
            }
        }

        func setTargetApp(pid: pid_t, bundleID: String?, appName: String) {
            enqueue { [self] in
                self.applyTargetAppOnWorker(pid: pid, bundleID: bundleID, appName: appName)
            }
        }

        func sampleNow(pid: pid_t, bundleID: String?, appName: String, trigger: ContextSignal.Trigger) {
            enqueue { [self] in
                self.cancelDebounceTimerOnWorker()
                self.performSampleOnWorker(pid: pid, bundleID: bundleID, appName: appName, trigger: trigger)
            }
        }

        func stop() {
            lock.withLock {
                if stopped { return }
                stopped = true
                onSignal = nil
                queuedWork.removeAll()
                if let source = wakeupSource, let rl = runLoop {
                    CFRunLoopSourceSignal(source)
                    CFRunLoopWakeUp(rl)
                    CFRunLoopStop(rl)
                }
            }
        }

        private func enqueue(_ work: @escaping @Sendable () -> Void) {
            lock.withLock {
                guard !stopped else { return }
                queuedWork.append(work)
                if let source = wakeupSource, let rl = runLoop {
                    CFRunLoopSourceSignal(source)
                    CFRunLoopWakeUp(rl)
                }
            }
        }

        private func run() {
            guard let rl = CFRunLoopGetCurrent() else {
                lock.withLock {
                    stopped = true
                    onSignal = nil
                    queuedWork.removeAll()
                }
                return
            }

            var context = CFRunLoopSourceContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil,
                equal: nil,
                hash: nil,
                schedule: nil,
                cancel: nil,
                perform: axWakeupSourceCallback
            )

            guard let source = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context) else {
                lock.withLock {
                    stopped = true
                    onSignal = nil
                    queuedWork.removeAll()
                }
                return
            }

            CFRunLoopAddSource(rl, source, .defaultMode)

            let shouldContinue: Bool = lock.withLock {
                if stopped {
                    return false
                }
                runLoop = rl
                wakeupSource = source
                return true
            }

            if shouldContinue {
                drainQueuedWorkOnWorker()
                while !isStopped {
                    autoreleasepool {
                        _ = CFRunLoopRunInMode(.defaultMode, 60.0, true)
                    }
                }
            }

            teardownOnWorker(runLoop: rl, fallbackSource: source)
        }

        fileprivate func drainQueuedWorkOnWorker() {
            while true {
                let batch: [@Sendable () -> Void] = lock.withLock {
                    if stopped || queuedWork.isEmpty {
                        return []
                    }
                    let items = queuedWork
                    queuedWork.removeAll(keepingCapacity: true)
                    return items
                }
                if batch.isEmpty { break }
                for item in batch {
                    if isStopped { return }
                    autoreleasepool {
                        item()
                    }
                }
            }
        }

        private func teardownOnWorker(runLoop rl: CFRunLoop, fallbackSource: CFRunLoopSource) {
            cancelDebounceTimerOnWorker()
            teardownObserverOnWorker(runLoop: rl)

            let registeredSource: CFRunLoopSource? = lock.withLock {
                let s = wakeupSource
                wakeupSource = nil
                runLoop = nil
                queuedWork.removeAll()
                onSignal = nil
                return s
            }

            let sourceToRemove = registeredSource ?? fallbackSource
            CFRunLoopRemoveSource(rl, sourceToRemove, .defaultMode)
            CFRunLoopSourceInvalidate(sourceToRemove)
        }

        private func applyTitlesEnabledOnWorker(_ enabled: Bool) {
            guard titlesEnabled != enabled else { return }
            titlesEnabled = enabled
            guard let rl = CFRunLoopGetCurrent() else { return }
            if !enabled {
                cancelDebounceTimerOnWorker()
                teardownObserverOnWorker(runLoop: rl)
            } else if currentPID > 0 {
                teardownObserverOnWorker(runLoop: rl)
                installObserverIfEligibleOnWorker(
                    runLoop: rl,
                    pid: currentPID,
                    bundleID: currentBundleID,
                    appName: currentAppName
                )
            }
        }

        private func applyTargetAppOnWorker(pid: pid_t, bundleID: String?, appName: String) {
            guard let rl = CFRunLoopGetCurrent() else { return }
            cancelDebounceTimerOnWorker()
            teardownObserverOnWorker(runLoop: rl)
            currentPID = pid
            currentBundleID = bundleID
            currentAppName = appName
            installObserverIfEligibleOnWorker(
                runLoop: rl,
                pid: pid,
                bundleID: bundleID,
                appName: appName
            )
        }

        private func installObserverIfEligibleOnWorker(
            runLoop rl: CFRunLoop,
            pid: pid_t,
            bundleID: String?,
            appName: String
        ) {
            guard titlesEnabled,
                  AXIsProcessTrusted(),
                  pid > 0,
                  !ContextEventSource.isSensitiveApp(bundleID: bundleID, appName: appName) else {
                return
            }

            var createdObserver: AXObserver?
            let createResult = AXObserverCreate(pid, axNotificationCallback, &createdObserver)
            guard createResult == .success, let observer = createdObserver else {
                return
            }

            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, ContextEventSource.axTimeoutSeconds)
            let refcon = Unmanaged.passUnretained(self).toOpaque()

            let notifications: [String] = [
                kAXFocusedWindowChangedNotification,
                kAXTitleChangedNotification,
                kAXFocusedUIElementChangedNotification
            ]

            var registeredAny = false
            for name in notifications {
                let err = AXObserverAddNotification(observer, appEl, name as CFString, refcon)
                if err == .success || err == .notificationAlreadyRegistered {
                    registeredAny = true
                }
            }

            let focusedWindow = copyElementAttribute(appEl, kAXFocusedWindowAttribute)
            if let focusedWindow {
                AXUIElementSetMessagingTimeout(focusedWindow, ContextEventSource.axTimeoutSeconds)
                let err = AXObserverAddNotification(
                    observer,
                    focusedWindow,
                    kAXTitleChangedNotification as CFString,
                    refcon
                )
                if err == .success || err == .notificationAlreadyRegistered {
                    observedWindowElement = focusedWindow
                    registeredAny = true
                }
            }

            guard registeredAny else {
                return
            }

            let obsSource = AXObserverGetRunLoopSource(observer)
            CFRunLoopAddSource(rl, obsSource, .defaultMode)
            self.observer = observer
            self.observedAppElement = appEl
        }

        private func teardownObserverOnWorker(runLoop rl: CFRunLoop) {
            guard let observer else {
                observedWindowElement = nil
                observedAppElement = nil
                return
            }
            if let winEl = observedWindowElement {
                AXObserverRemoveNotification(observer, winEl, kAXTitleChangedNotification as CFString)
                observedWindowElement = nil
            }
            if let appEl = observedAppElement {
                AXObserverRemoveNotification(observer, appEl, kAXFocusedWindowChangedNotification as CFString)
                AXObserverRemoveNotification(observer, appEl, kAXTitleChangedNotification as CFString)
                AXObserverRemoveNotification(observer, appEl, kAXFocusedUIElementChangedNotification as CFString)
                observedAppElement = nil
            }
            let obsSource = AXObserverGetRunLoopSource(observer)
            CFRunLoopRemoveSource(rl, obsSource, .defaultMode)
            self.observer = nil
        }

        private func refreshWindowTitleObserverOnWorker() {
            guard let observer, let appEl = observedAppElement else { return }
            if let oldWindow = observedWindowElement {
                AXObserverRemoveNotification(observer, oldWindow, kAXTitleChangedNotification as CFString)
                observedWindowElement = nil
            }
            guard let newWindow = copyElementAttribute(appEl, kAXFocusedWindowAttribute) else { return }
            AXUIElementSetMessagingTimeout(newWindow, ContextEventSource.axTimeoutSeconds)
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            let err = AXObserverAddNotification(
                observer,
                newWindow,
                kAXTitleChangedNotification as CFString,
                refcon
            )
            if err == .success || err == .notificationAlreadyRegistered {
                observedWindowElement = newWindow
            }
        }

        fileprivate func handleAXNotificationOnWorker(_ notification: String) {
            guard !isStopped, titlesEnabled, currentPID > 0 else { return }
            switch notification {
            case kAXFocusedWindowChangedNotification:
                refreshWindowTitleObserverOnWorker()
                cancelDebounceTimerOnWorker()
                performSampleOnWorker(
                    pid: currentPID,
                    bundleID: currentBundleID,
                    appName: currentAppName,
                    trigger: .axWindow
                )
            case kAXTitleChangedNotification:
                scheduleDebouncedSampleOnWorker(trigger: .axTitle)
            case kAXFocusedUIElementChangedNotification:
                scheduleDebouncedSampleOnWorker(trigger: .axFocus)
            default:
                break
            }
        }

        private func scheduleDebouncedSampleOnWorker(trigger: ContextSignal.Trigger) {
            guard let rl = CFRunLoopGetCurrent() else { return }
            // 同窗口内合并防抖时保留更有信息量的 axTitle 触发类型。
            if pendingDebounceTrigger != .axTitle {
                pendingDebounceTrigger = trigger
            }

            let fireDate = CFAbsoluteTimeGetCurrent() + ContextEventSource.debounceInterval
            if let existing = debounceTimer, CFRunLoopTimerIsValid(existing) {
                CFRunLoopTimerSetNextFireDate(existing, fireDate)
                return
            }

            var timerContext = CFRunLoopTimerContext(
                version: 0,
                info: Unmanaged.passUnretained(self).toOpaque(),
                retain: nil,
                release: nil,
                copyDescription: nil
            )
            if let timer = CFRunLoopTimerCreate(
                kCFAllocatorDefault,
                fireDate,
                0,
                0,
                0,
                axDebounceTimerCallback,
                &timerContext
            ) {
                debounceTimer = timer
                CFRunLoopAddTimer(rl, timer, .defaultMode)
            }
        }

        fileprivate func fireDebounceTimerOnWorker() {
            let trigger = pendingDebounceTrigger ?? .axTitle
            debounceTimer = nil
            pendingDebounceTrigger = nil
            guard !isStopped, titlesEnabled, currentPID > 0 else { return }
            performSampleOnWorker(
                pid: currentPID,
                bundleID: currentBundleID,
                appName: currentAppName,
                trigger: trigger
            )
        }

        private func cancelDebounceTimerOnWorker() {
            if let timer = debounceTimer {
                CFRunLoopTimerInvalidate(timer)
                debounceTimer = nil
            }
            pendingDebounceTrigger = nil
        }

        private func performSampleOnWorker(
            pid: pid_t,
            bundleID: String?,
            appName: String,
            trigger: ContextSignal.Trigger
        ) {
            guard !isStopped else { return }
            let now = ProcessInfo.processInfo.systemUptime

            if ContextEventSource.isSensitiveApp(bundleID: bundleID, appName: appName) {
                emit(ContextSignal(
                    timestamp: now,
                    pid: pid,
                    bundleID: bundleID,
                    appName: appName,
                    isSensitive: true,
                    trigger: trigger
                ))
                return
            }

            guard titlesEnabled, AXIsProcessTrusted(), pid > 0 else {
                emit(ContextSignal(
                    timestamp: now,
                    pid: pid,
                    bundleID: bundleID,
                    appName: appName,
                    trigger: trigger
                ))
                return
            }

            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, ContextEventSource.axTimeoutSeconds)

            let focusedEl = copyElementAttribute(appEl, kAXFocusedUIElementAttribute)
            var focusRole = ""
            var focusSubrole = ""
            if let focusedEl {
                AXUIElementSetMessagingTimeout(focusedEl, ContextEventSource.axTimeoutSeconds)
                focusRole = copyStringAttribute(focusedEl, kAXRoleAttribute)
                focusSubrole = copyStringAttribute(focusedEl, kAXSubroleAttribute)
            }

            if focusRole == "AXSecureTextField" || focusSubrole == "AXSecureTextField" {
                emit(ContextSignal(
                    timestamp: now,
                    pid: pid,
                    bundleID: bundleID,
                    appName: appName,
                    isSensitive: true,
                    trigger: trigger
                ))
                return
            }

            guard let windowEl = copyElementAttribute(appEl, kAXFocusedWindowAttribute) else {
                let sensitive = ContextEventSource.isSensitiveContent(
                    role: focusRole,
                    subrole: focusSubrole,
                    title: "",
                    section: ""
                )
                emit(ContextSignal(
                    timestamp: now,
                    pid: pid,
                    bundleID: bundleID,
                    appName: appName,
                    focusedRole: sensitive ? "" : ContextEventSource.safeFocusedRole(for: focusRole),
                    isSensitive: sensitive,
                    trigger: trigger
                ))
                return
            }

            AXUIElementSetMessagingTimeout(windowEl, ContextEventSource.axTimeoutSeconds)
            let windowRole = copyStringAttribute(windowEl, kAXRoleAttribute)
            let windowSubrole = copyStringAttribute(windowEl, kAXSubroleAttribute)
            let rawTitle = copyStringAttribute(windowEl, kAXTitleAttribute)
            let edited = copyBoolAttribute(windowEl, "AXEdited") ?? false
            let rawDocument = copyDocumentAttribute(windowEl)

            // 窗口本身已命中无痕或敏感字段时立即熔断，不再向下或向上探测任何节点。
            if ContextEventSource.isSensitiveContent(
                role: windowRole,
                subrole: windowSubrole,
                title: rawTitle,
                section: rawDocument
            ) {
                emit(ContextSignal(
                    timestamp: now,
                    pid: pid,
                    bundleID: bundleID,
                    appName: appName,
                    isSensitive: true,
                    trigger: trigger
                ))
                return
            }

            var rawSection = ""
            var rawWebURL = ""
            var rawClues: [String] = []
            var hitSecureChild = false

            // 1. 焦点元素及祖先链浅提取（严格上限 4 层，绝不读 AXValue）
            if let focusedEl {
                if ContextEventSource.safeSectionRoles.contains(focusRole) {
                    rawSection = copySafeLabel(focusedEl, role: focusRole)
                } else if focusRole == "AXWebArea" {
                    rawWebURL = copyURLStringAttribute(focusedEl, "AXURL")
                    let webTitle = copyStringAttribute(focusedEl, kAXTitleAttribute)
                    if !webTitle.isEmpty {
                        rawClues.append(webTitle)
                    }
                }

                var cursor: AXUIElement = focusedEl
                for _ in 0..<ContextEventSource.maxAncestorHops {
                    guard let parent = copyElementAttribute(cursor, kAXParentAttribute) else { break }
                    if CFEqual(parent, windowEl) { break }
                    AXUIElementSetMessagingTimeout(parent, ContextEventSource.axTimeoutSeconds)
                    let parentRole = copyStringAttribute(parent, kAXRoleAttribute)
                    if parentRole == "AXWindow" || parentRole == "AXApplication" { break }

                    if ContextEventSource.safeContainerRoles.contains(parentRole) {
                        if let selectedLabel = copyFirstSelectedChildLabel(
                            from: parent,
                            hitSecureField: &hitSecureChild
                        ) {
                            if rawSection.isEmpty {
                                rawSection = selectedLabel
                            }
                            rawClues.append(selectedLabel)
                        }
                        if hitSecureChild { break }
                    } else if parentRole == "AXWebArea" {
                        if rawWebURL.isEmpty {
                            rawWebURL = copyURLStringAttribute(parent, "AXURL")
                        }
                        let webTitle = copyStringAttribute(parent, kAXTitleAttribute)
                        if !webTitle.isEmpty {
                            rawClues.append(webTitle)
                        }
                    }

                    cursor = parent
                }
            }

            // 2. 窗口顶层浅探测（最多 8 个直接子节点，每个节点 0.08s 超时）
            if !hitSecureChild {
                let topChildren = copyChildrenElements(
                    windowEl,
                    maxCount: ContextEventSource.maxWindowShallowChildren
                )
                var toolbarCluesAdded = 0
                var subProbeBudget = ContextEventSource.maxSubProbeBudget

                for child in topChildren {
                    AXUIElementSetMessagingTimeout(child, ContextEventSource.axTimeoutSeconds)
                    let childRole = copyStringAttribute(child, kAXRoleAttribute)

                    switch childRole {
                    case "AXTabGroup":
                        if let tabTitle = copyFirstSelectedChildLabel(
                            from: child,
                            hitSecureField: &hitSecureChild
                        ) {
                            rawClues.append(tabTitle)
                        }
                        if hitSecureChild { break }
                        if rawWebURL.isEmpty && subProbeBudget > 0 {
                            probeShallowWebArea(
                                in: child,
                                budget: &subProbeBudget,
                                rawWebURL: &rawWebURL,
                                rawClues: &rawClues
                            )
                        }

                    case "AXToolbar":
                        if toolbarCluesAdded < ContextEventSource.maxToolbarClues {
                            let toolbarItems = copyChildrenElements(
                                child,
                                maxCount: ContextEventSource.maxToolbarChildren
                            )
                            for item in toolbarItems where toolbarCluesAdded < ContextEventSource.maxToolbarClues {
                                AXUIElementSetMessagingTimeout(item, ContextEventSource.axTimeoutSeconds)
                                let itemRole = copyStringAttribute(item, kAXRoleAttribute)
                                guard ContextEventSource.safeToolbarClueRoles.contains(itemRole) else {
                                    continue
                                }
                                let text = copySafeLabel(item, role: itemRole)
                                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !trimmed.isEmpty, trimmed.count <= ContextEventSource.maxClueLength {
                                    rawClues.append(trimmed)
                                    toolbarCluesAdded += 1
                                }
                            }
                        }

                    case "AXWebArea":
                        if rawWebURL.isEmpty {
                            rawWebURL = copyURLStringAttribute(child, "AXURL")
                        }
                        let webTitle = copyStringAttribute(child, kAXTitleAttribute)
                        if !webTitle.isEmpty {
                            rawClues.append(webTitle)
                        }

                    case "AXSplitGroup", "AXScrollArea", "AXGroup":
                        if rawWebURL.isEmpty && subProbeBudget > 0 {
                            probeShallowWebArea(
                                in: child,
                                budget: &subProbeBudget,
                                rawWebURL: &rawWebURL,
                                rawClues: &rawClues
                            )
                        }

                    default:
                        break
                    }

                    if hitSecureChild { break }
                }
            }

            // 读取期间若焦点窗口已切换，放弃本次混合样本避免跨窗串味。
            if let verifiedWindow = copyElementAttribute(appEl, kAXFocusedWindowAttribute),
               !CFEqual(windowEl, verifiedWindow) {
                return
            }

            if hitSecureChild {
                emit(ContextSignal(
                    timestamp: now,
                    pid: pid,
                    bundleID: bundleID,
                    appName: appName,
                    isSensitive: true,
                    trigger: trigger
                ))
                return
            }

            let signal = ContextEventSource.buildSignal(
                timestamp: now,
                pid: pid,
                bundleID: bundleID,
                appName: appName,
                windowRole: windowRole,
                windowSubrole: windowSubrole,
                focusRole: focusRole,
                focusSubrole: focusSubrole,
                rawTitle: rawTitle,
                rawSection: rawSection,
                rawDocument: rawDocument,
                rawWebURL: rawWebURL,
                rawClues: rawClues,
                isEdited: edited,
                trigger: trigger
            )
            emit(signal)
        }

        private func copySafeLabel(_ element: AXUIElement, role: String) -> String {
            let title = copyStringAttribute(element, kAXTitleAttribute)
            if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return title
            }
            if ContextEventSource.safeDescriptionRoles.contains(role) {
                return copyStringAttribute(element, kAXDescriptionAttribute)
            }
            return ""
        }

        private func copyFirstSelectedChildLabel(
            from container: AXUIElement,
            hitSecureField: inout Bool
        ) -> String? {
            var selected: CFArray?
            guard AXUIElementCopyAttributeValues(
                container,
                kAXSelectedChildrenAttribute as CFString,
                0,
                1,
                &selected
            ) == .success,
                  let first = (selected as? [AnyObject])?.first,
                  CFGetTypeID(first) == AXUIElementGetTypeID() else {
                return nil
            }
            let selectedEl = first as! AXUIElement
            AXUIElementSetMessagingTimeout(selectedEl, ContextEventSource.axTimeoutSeconds)
            let selectedRole = copyStringAttribute(selectedEl, kAXRoleAttribute)
            let selectedSubrole = copyStringAttribute(selectedEl, kAXSubroleAttribute)
            if selectedRole == "AXSecureTextField" || selectedSubrole == "AXSecureTextField" {
                hitSecureField = true
                return nil
            }
            guard ContextEventSource.safeSectionRoles.contains(selectedRole) ||
                  ContextEventSource.safeDescriptionRoles.contains(selectedRole) ||
                  selectedRole == "AXGroup" else {
                return nil
            }
            let label = copySafeLabel(selectedEl, role: selectedRole)
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        private func copyChildrenElements(_ element: AXUIElement, maxCount: Int) -> [AXUIElement] {
            guard maxCount > 0 else { return [] }
            var children: CFArray?
            guard AXUIElementCopyAttributeValues(
                element,
                kAXChildrenAttribute as CFString,
                0,
                CFIndex(maxCount),
                &children
            ) == .success,
                  let list = children as? [AnyObject] else {
                return []
            }
            var result: [AXUIElement] = []
            result.reserveCapacity(list.count)
            for item in list where CFGetTypeID(item) == AXUIElementGetTypeID() {
                result.append(item as! AXUIElement)
            }
            return result
        }

        private func probeShallowWebArea(
            in container: AXUIElement,
            budget: inout Int,
            rawWebURL: inout String,
            rawClues: inout [String]
        ) {
            guard rawWebURL.isEmpty, budget > 0 else { return }
            let limit = min(4, budget)
            let children = copyChildrenElements(container, maxCount: limit)
            for child in children {
                guard rawWebURL.isEmpty, budget > 0 else { break }
                budget -= 1
                AXUIElementSetMessagingTimeout(child, ContextEventSource.axTimeoutSeconds)
                let role = copyStringAttribute(child, kAXRoleAttribute)
                if role == "AXWebArea" {
                    rawWebURL = copyURLStringAttribute(child, "AXURL")
                    let webTitle = copyStringAttribute(child, kAXTitleAttribute)
                    if !webTitle.isEmpty {
                        rawClues.append(webTitle)
                    }
                    break
                }
            }
        }

        private func copyURLStringAttribute(_ element: AXUIElement, _ attribute: String) -> String {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
                  let value else {
                return ""
            }
            if let url = value as? URL {
                return String(url.absoluteString.prefix(512))
            }
            if let text = value as? String {
                return String(text.prefix(512))
            }
            return ""
        }

        private func emit(_ signal: ContextSignal) {
            let callback: (@Sendable (ContextSignal) -> Void)? = lock.withLock {
                guard !stopped else { return nil }
                return onSignal
            }
            callback?(signal)
        }

        private func copyElementAttribute(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
                  let value,
                  CFGetTypeID(value) == AXUIElementGetTypeID() else {
                return nil
            }
            return (value as! AXUIElement)
        }

        private func copyStringAttribute(_ element: AXUIElement, _ attribute: String) -> String {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
                  let text = value as? String else {
                return ""
            }
            return String(text.prefix(256))
        }

        private func copyDocumentAttribute(_ element: AXUIElement) -> String {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXDocumentAttribute as CFString, &value) == .success,
                  let value else {
                return ""
            }
            if let text = value as? String {
                return String(text.prefix(512))
            }
            if let url = value as? URL {
                return String(url.absoluteString.prefix(512))
            }
            return ""
        }

        private func copyBoolAttribute(_ element: AXUIElement, _ attribute: String) -> Bool? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
                return nil
            }
            return value as? Bool
        }
    }

    // MARK: - 自检

    static func check() -> Bool {
        // 1. 敏感应用过滤
        guard isSensitiveApp(bundleID: "com.1password.1password", appName: "1Password"),
              isSensitiveApp(bundleID: "com.bitwarden.desktop", appName: "Bitwarden"),
              isSensitiveApp(bundleID: "org.keepassxc.keepassxc", appName: "KeePassXC"),
              isSensitiveApp(bundleID: "com.apple.Passwords", appName: "密码"),
              isSensitiveApp(bundleID: nil, appName: "Passwords"),
              isSensitiveApp(bundleID: "com.apple.keychainaccess", appName: "Keychain Access"),
              isSensitiveApp(bundleID: nil, appName: "钥匙串访问"),
              isSensitiveApp(bundleID: nil, appName: "密码管理器"),
              !isSensitiveApp(bundleID: "com.apple.Safari", appName: "Safari"),
              !isSensitiveApp(bundleID: "com.apple.dt.Xcode", appName: "Xcode"),
              !isSensitiveApp(bundleID: "com.electron.lark", appName: "飞书") else {
            return false
        }

        // 2. 敏感字段与无痕模式过滤
        guard isSensitiveContent(role: "AXSecureTextField", subrole: "", title: "登录", section: ""),
              isSensitiveContent(role: "AXTextField", subrole: "AXSecureTextField", title: "登录", section: ""),
              isSensitiveContent(role: "AXTextField", subrole: "", title: "Enter Password", section: ""),
              isSensitiveContent(role: "AXWindow", subrole: "", title: "输入验证码", section: ""),
              isSensitiveContent(role: "AXWindow", subrole: "", title: "Passcode Settings", section: ""),
              isSensitiveContent(role: "AXWindow", subrole: "", title: "Credential Manager", section: ""),
              isSensitiveContent(role: "AXWindow", subrole: "", title: "Safari — Private Browsing", section: ""),
              isSensitiveContent(role: "AXWindow", subrole: "", title: "New Incognito Tab", section: ""),
              isSensitiveContent(role: "AXWindow", subrole: "", title: "InPrivate Window", section: ""),
              isSensitiveContent(role: "AXWindow", subrole: "", title: "无痕浏览 - Chrome", section: ""),
              isSensitiveContent(role: "AXWindow", subrole: "", title: "隐私浏览", section: ""),
              isSensitiveContent(role: "AXButton", subrole: "", title: "设置", section: "修改口令"),
              !isSensitiveContent(role: "AXWindow", subrole: "AXStandardWindow", title: "ContextEngine.swift", section: "HUD") else {
            return false
        }

        // 3. 暂态弹窗识别
        guard isTransientDialog(windowRole: "AXSheet", windowSubrole: "", title: ""),
              isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXDialog", title: "设置"),
              isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXSystemDialog", title: "确认"),
              isTransientDialog(windowRole: "AXPopover", windowSubrole: "", title: ""),
              isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXFloatingWindow", title: ""),
              isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", title: "导出"),
              isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", title: "打印"),
              isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", title: "打开"),
              isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", title: "存储"),
              isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", title: "保存"),
              isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", title: "Save"),
              isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", title: "Open"),
              isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", title: "Print"),
              isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", title: "Export"),
              !isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", title: "导出季度报表.pdf"),
              !isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", title: "ContextEngine.swift") else {
            return false
        }

        // 4. sanitizeDocumentHint 脱敏
        let fileHint = sanitizeDocumentHint("file:///Users/kuku/Docs/2026%20%E4%B8%8A%E7%BA%BF%E5%85%AC%E5%91%8A.docx")
        guard fileHint == "2026 上线公告" else { return false }

        let fileWithQuery = sanitizeDocumentHint("file:///Users/kuku/report.final.pdf?token=secret#page2")
        guard fileWithQuery == "report.final" else { return false }

        let webWithSecrets = sanitizeDocumentHint(
            "https://alice:topsecret@github.com/go1f/mokuku/pull/99?token=xyz123#diff-1"
        )
        guard webWithSecrets == "github.com/go1f",
              !webWithSecrets.contains("alice"),
              !webWithSecrets.contains("topsecret"),
              !webWithSecrets.contains("token"),
              !webWithSecrets.contains("xyz123"),
              !webWithSecrets.contains("diff") else {
            return false
        }

        let webWithUUID = sanitizeDocumentHint(
            "https://docs.example.com/550e8400-e29b-41d4-a716-446655440000/private?auth=1#sec"
        )
        guard webWithUUID == "docs.example.com" else { return false }

        let webRoot = sanitizeDocumentHint("https://example.com/?session=abc#top")
        guard webRoot == "example.com" else { return false }

        guard sanitizeDocumentHint("mailto:user@example.com").isEmpty,
              sanitizeDocumentHint("file:///").isEmpty else {
            return false
        }

        // 4.1 升级后的项目路径脱敏：保留 上级目录/文件名主干，绝不泄露 /Users/<username> 或泛化目录
        let projectPath = sanitizeDocumentHint(
            "/Users/kojyufu/OiOiOi/kukusitwhat/Sources/Mokuku/Thread/MokukuThread.swift"
        )
        guard projectPath == "Thread/MokukuThread",
              !projectPath.contains("kojyufu"),
              !projectPath.contains("Users") else {
            return false
        }
        guard sanitizeDocumentHint("~/Desktop/weekly-notes.md") == "weekly-notes",
              sanitizeDocumentHint("~/Documents/roadmap.docx") == "roadmap",
              sanitizeDocumentHint("~/Downloads/archive.zip") == "archive",
              sanitizeDocumentHint("/tmp/scratch.txt") == "scratch",
              sanitizeDocumentHint("/Users/alice/private.txt") == "private" else {
            return false
        }

        // 4.2 normalizeClues 清洗、去重、过滤过短/纯符号/标题已含项、限 4 条与单条 <= 48 字
        let longClue = String(repeating: "深度感知上下文线索", count: 8)
        let clues = normalizeClues(
            [
                "\u{200B}  \t",
                "a",
                "---",
                "•••",
                "MokukuThread.swift",
                "\u{200B}需求评审\t方案\n",
                "需求评审 方案",
                "GitHub",
                "github",
                longClue,
                "Thread/MokukuThread",
                "会被截断的第五条线索"
            ],
            excluding: ["MokukuThread.swift — kukusitwhat", "侧边栏"]
        )
        guard clues.count == 4,
              clues[0] == "需求评审 方案",
              clues[1] == "GitHub",
              clues[2].count == maxClueLength,
              clues[3] == "Thread/MokukuThread" else {
            return false
        }

        // 4.3 敏感线索整体熔断 + 新字段默认兼容性
        let legacySignal = ContextSignal(
            timestamp: 12,
            pid: 99,
            appName: "Xcode",
            windowTitle: "App.swift",
            trigger: .activation
        )
        guard legacySignal.webHostHint.isEmpty,
              legacySignal.clues.isEmpty,
              legacySignal.focusedRole.isEmpty else {
            return false
        }

        let fusedByClue = buildSignal(
            timestamp: 15,
            pid: 100,
            bundleID: "com.google.Chrome",
            appName: "Google Chrome",
            windowRole: "AXWindow",
            focusRole: "AXTextArea",
            rawTitle: "登录中心 - Chrome",
            rawSection: "安全校验",
            rawDocument: "/Users/kojyufu/OiOiOi/kukusitwhat/Sources/Mokuku/Thread/MokukuThread.swift",
            rawWebURL: "https://github.com/go1f/mokuku",
            rawClues: ["二次验证 OTP 码", "主窗口"],
            isEdited: true,
            trigger: .axFocus
        )
        guard fusedByClue.isSensitive,
              fusedByClue.windowTitle.isEmpty,
              fusedByClue.section.isEmpty,
              fusedByClue.documentHint.isEmpty,
              fusedByClue.webHostHint.isEmpty,
              fusedByClue.clues.isEmpty,
              fusedByClue.focusedRole.isEmpty,
              !fusedByClue.isEdited else {
            return false
        }

        let fusedByToken = buildSignal(
            timestamp: 16,
            pid: 100,
            bundleID: "com.google.Chrome",
            appName: "Google Chrome",
            focusRole: "AXWebArea",
            rawTitle: "开发者后台",
            rawClues: ["Access Token 管理"],
            trigger: .axTitle
        )
        guard fusedByToken.isSensitive,
              fusedByToken.windowTitle.isEmpty,
              fusedByToken.clues.isEmpty else {
            return false
        }

        let richSignal = buildSignal(
            timestamp: 18,
            pid: 101,
            bundleID: "com.microsoft.VSCode",
            appName: "Visual Studio Code",
            windowRole: "AXWindow",
            focusRole: "AXTextArea",
            rawTitle: "MokukuThread.swift — kukusitwhat",
            rawSection: "Thread",
            rawDocument: "/Users/kojyufu/OiOiOi/kukusitwhat/Sources/Mokuku/Thread/MokukuThread.swift",
            rawWebURL: "https://github.com/go1f/mokuku/pull/42?tab=files#top",
            rawClues: ["V2.2 架构", "MokukuThread.swift"],
            isEdited: true,
            trigger: .axFocus
        )
        guard !richSignal.isSensitive,
              richSignal.webHostHint == "github.com/go1f",
              richSignal.documentHint == "Thread/MokukuThread",
              richSignal.focusedRole == "AXTextArea",
              richSignal.clues.contains("V2.2 架构"),
              richSignal.clues.contains("Thread/MokukuThread"),
              !richSignal.clues.contains("MokukuThread.swift") else {
            return false
        }

        let unsafeRoleSignal = buildSignal(
            timestamp: 19,
            pid: 101,
            bundleID: "com.apple.Safari",
            appName: "Safari",
            focusRole: "AXUnknownPrivateWidget",
            rawTitle: "Swift Evolution",
            trigger: .axTitle
        )
        guard !unsafeRoleSignal.isSensitive,
              unsafeRoleSignal.focusedRole.isEmpty else {
            return false
        }

        // 5. 专用线程生命周期：start / setTargetApp / sampleNow / stop 无崩溃且在专用线程执行
        final class SignalCapture: @unchecked Sendable {
            private let lock = NSLock()
            var signals: [ContextSignal] = []
            var threadNames: [String] = []
            let semaphore = DispatchSemaphore(value: 0)

            func record(_ signal: ContextSignal, threadName: String) {
                lock.withLock {
                    signals.append(signal)
                    threadNames.append(threadName)
                }
                semaphore.signal()
            }

            func snapshot() -> ([ContextSignal], [String]) {
                lock.withLock { (signals, threadNames) }
            }
        }

        let capture = SignalCapture()
        let source = ContextEventSource()
        source.start(titlesEnabled: false) { signal in
            capture.record(signal, threadName: Thread.current.name ?? "")
        }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        source.setTargetApp(pid: selfPID, bundleID: "com.apple.Safari", appName: "Safari")
        source.sampleNow(pid: selfPID, bundleID: "com.apple.Safari", appName: "Safari", trigger: .activation)
        guard capture.semaphore.wait(timeout: .now() + 2.0) == .success else {
            source.stop()
            return false
        }

        // 敏感应用采样必须返回 isSensitive == true 且清空标题/字段/文档
        source.setTargetApp(pid: selfPID, bundleID: "com.1password.1password", appName: "1Password")
        source.sampleNow(pid: selfPID, bundleID: "com.1password.1password", appName: "1Password", trigger: .activation)
        guard capture.semaphore.wait(timeout: .now() + 2.0) == .success else {
            source.stop()
            return false
        }

        source.setTitlesEnabled(true)
        source.setTitlesEnabled(false)
        source.stop()
        source.stop() // 可重复调用

        // 支持 stop 后重启并再次安全关闭
        source.start(titlesEnabled: false) { _ in }
        source.setTargetApp(pid: 0, bundleID: nil, appName: "")
        source.stop()

        let (signals, threadNames) = capture.snapshot()
        guard signals.count >= 2,
              signals[0].appName == "Safari",
              signals[0].trigger == .activation,
              !signals[0].isSensitive,
              signals[1].appName == "1Password",
              signals[1].isSensitive,
              signals[1].windowTitle.isEmpty,
              signals[1].section.isEmpty,
              signals[1].documentHint.isEmpty,
              threadNames.allSatisfy({ $0 == workerThreadName }) else {
            return false
        }

        // V2.3.1 系统资源告警与 AXButton 噪声过滤校验（不误伤正常开发标题）
        guard isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", title: "内存占用高"),
              isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", title: "High Memory Usage"),
              !isTransientDialog(windowRole: "AXWindow", windowSubrole: "AXStandardWindow", title: "优化内存分配策略"),
              !safeSectionRoles.contains("AXButton"),
              !safeSectionRoles.contains("AXMenuItem") else {
            return false
        }
        let strippedAlertSignal = buildSignal(
            timestamp: 99,
            pid: 555,
            bundleID: "com.deepseek.dsh",
            appName: "DeepSeek Harness",
            focusRole: "AXButton",
            rawTitle: "优化内存分配策略 — DeepSeek Harness",
            rawSection: "内存占用高",
            rawClues: ["内存占用高", "任务面板"],
            trigger: .axFocus
        )
        guard !strippedAlertSignal.isTransientDialog,
              strippedAlertSignal.section.isEmpty,
              strippedAlertSignal.clues == ["任务面板"] else {
            return false
        }

        return true
    }
}

private let axWakeupSourceCallback: @convention(c) (UnsafeMutableRawPointer?) -> Void = { info in
    guard let info else { return }
    let session = Unmanaged<ContextEventSource.WorkerSession>.fromOpaque(info).takeUnretainedValue()
    session.drainQueuedWorkOnWorker()
}

private let axNotificationCallback: AXObserverCallback = { _, _, notification, refcon in
    guard let refcon else { return }
    let session = Unmanaged<ContextEventSource.WorkerSession>.fromOpaque(refcon).takeUnretainedValue()
    session.handleAXNotificationOnWorker(notification as String)
}

private let axDebounceTimerCallback: CFRunLoopTimerCallBack = { _, info in
    guard let info else { return }
    let session = Unmanaged<ContextEventSource.WorkerSession>.fromOpaque(info).takeUnretainedValue()
    session.fireDebounceTimerOnWorker()
}
