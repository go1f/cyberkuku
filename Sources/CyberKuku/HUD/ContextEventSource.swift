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
    static let workerThreadName = "com.kojyufu.cyberkuku.ax-observer"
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

    private static let sensitiveContentKeywords: [String] = [
        "password",
        "passcode",
        "credential",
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
        "AXRow",
        "AXButton",
        "AXMenuItem"
    ]

    private static let safeContainerRoles: Set<String> = [
        "AXTabGroup",
        "AXOutline",
        "AXList"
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

    static func isSensitiveContent(role: String, subrole: String, title: String, section: String) -> Bool {
        if role == "AXSecureTextField" || subrole == "AXSecureTextField" {
            return true
        }
        let combined = "\(title) \(section)".lowercased()
        return sensitiveContentKeywords.contains { combined.contains($0) }
    }

    static func isTransientDialog(windowRole: String, windowSubrole: String, title: String) -> Bool {
        if transientWindowRoles.contains(windowRole) || transientWindowRoles.contains(windowSubrole) {
            return true
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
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
        let candidate = stem.isEmpty ? last : stem
        return cleanHintText(candidate)
    }

    private static func sanitizeWebURLString(_ raw: String) -> String {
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

    private static func cleanHintText(_ raw: String) -> String {
        let cleaned = String(raw.unicodeScalars.filter { scalar in
            scalar.properties.generalCategory != .format &&
            scalar.properties.generalCategory != .control
        })
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return String(cleaned.prefix(80))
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

            var rawSection = ""
            if let focusedEl {
                if ContextEventSource.safeSectionRoles.contains(focusRole) {
                    rawSection = copyStringAttribute(focusedEl, kAXTitleAttribute)
                }
                if rawSection.isEmpty, let parent = copyElementAttribute(focusedEl, kAXParentAttribute) {
                    AXUIElementSetMessagingTimeout(parent, ContextEventSource.axTimeoutSeconds)
                    let parentRole = copyStringAttribute(parent, kAXRoleAttribute)
                    if ContextEventSource.safeContainerRoles.contains(parentRole) {
                        var selected: CFArray?
                        if AXUIElementCopyAttributeValues(
                            parent,
                            kAXSelectedChildrenAttribute as CFString,
                            0,
                            1,
                            &selected
                        ) == .success,
                           let first = (selected as? [AnyObject])?.first,
                           CFGetTypeID(first) == AXUIElementGetTypeID() {
                            let selectedEl = first as! AXUIElement
                            AXUIElementSetMessagingTimeout(selectedEl, ContextEventSource.axTimeoutSeconds)
                            let selectedRole = copyStringAttribute(selectedEl, kAXRoleAttribute)
                            if ContextEventSource.safeSectionRoles.contains(selectedRole) {
                                rawSection = copyStringAttribute(selectedEl, kAXTitleAttribute)
                            }
                        }
                    }
                }
            }

            // 读取期间若焦点窗口已切换，放弃本次混合样本避免跨窗串味。
            if let verifiedWindow = copyElementAttribute(appEl, kAXFocusedWindowAttribute),
               !CFEqual(windowEl, verifiedWindow) {
                return
            }

            let sanitizedDoc = ContextEventSource.sanitizeDocumentHint(rawDocument)
            let sensitive = ContextEventSource.isSensitiveContent(
                role: focusRole,
                subrole: focusSubrole,
                title: rawTitle,
                section: rawSection
            ) || ContextEventSource.isSensitiveContent(
                role: windowRole,
                subrole: windowSubrole,
                title: rawDocument,
                section: sanitizedDoc
            )

            if sensitive {
                emit(ContextSignal(
                    timestamp: now,
                    pid: pid,
                    bundleID: bundleID,
                    appName: appName,
                    windowTitle: "",
                    section: "",
                    documentHint: "",
                    isEdited: false,
                    isTransientDialog: false,
                    isSensitive: true,
                    trigger: trigger
                ))
                return
            }

            let transient = ContextEventSource.isTransientDialog(
                windowRole: windowRole,
                windowSubrole: windowSubrole,
                title: rawTitle
            )

            emit(ContextSignal(
                timestamp: now,
                pid: pid,
                bundleID: bundleID,
                appName: appName,
                windowTitle: rawTitle,
                section: rawSection,
                documentHint: sanitizedDoc,
                isEdited: edited,
                isTransientDialog: transient,
                isSensitive: false,
                trigger: trigger
            ))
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
            "https://alice:topsecret@github.com/go1f/cyberkuku/pull/99?token=xyz123#diff-1"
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
