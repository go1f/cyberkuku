import AppKit
import SwiftUI
import ApplicationServices

/// 「刚才干嘛来着？」（Thread）主控（事件驱动感知 × 在线语义大脑 × 情绪渐进三线助记）：
/// - 100% 鼠标穿透纯抬头显示，不贪婪拦截点击，移近即退透至 0.06；
/// - 后台独立线程 `AXObserver` 事件驱动感知窗口标题、焦点分区与脱敏文档路径，切页/换频道即刻响应；
/// - 始终在线的 OpenAI 兼容语义引擎（默认支持本机 Magpie 并发工作池，也可自由配置远端 HTTPS 模型与 Keychain 密钥），
///   异步跨应用归并同一件事并提炼 4–6 字漫画短标题，断网/超时秒退本机规则；
/// - 情绪渐进展开大半径手绘星轨（未来 · 当下 · 过去），收拢后归还墨咕原本的手绘对话框轻声助记「过去做的事」；
/// - 右键墨咕或菜单栏提供一秒纠偏（`刚才判断错了 ▸`），用户裁决永久高于模型。
@MainActor
final class MokukuThread: NSObject, ObservableObject, NSMenuDelegate {
    static var registration: ExtensionRegistration {
        ExtensionRegistration(
            id: "thread",
            title: "刚才干嘛来着？",
            detail: "情绪渐进的手绘漫画大星轨（Thread），事件驱动感知与可选语义大脑在线助记未来·当下·过去。",
            symbol: "sparkles",
            builtIn: true
        ) { context in
            let thread = MokukuThread(
                companion: context.companion,
                bubbles: context.bubbles,
                openSettings: context.openSettings
            )
            thread.start()
            return ActiveExtension(
                configuration: { AnyView(ThreadSettings(thread: thread)) },
                makeMenu: { thread.statusSubmenu },
                stop: { thread.stop() }
            )
        }
    }

    let diagnostics = HUDDiagnostics()
    private weak var companion: CompanionStage?
    private let bubbles: BubbleOutput?
    private let openSettingsAction: () -> Void
    private let displayCoverage: @MainActor () -> Set<CGDirectDisplayID>
    private let useKeychain: Bool

    let engine = ContextEngine()
    private let eventSource = ContextEventSource()
    let semantic = SemanticWorker()
    private let router = DisplayRouter()
    private let canvas = OrbitCanvasController()

    private let defaults: UserDefaults
    private var started = false
    private var loopTask: Task<Void, Never>?
    private var revealDelayTask: Task<Void, Never>?
    private var foldTask: Task<Void, Never>?
    private var modelTestTask: Task<Void, Never>?
    private var pointerTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenObserver: NSObjectProtocol?

    private var revision = 0
    private var demoStart: Double?
    private var lastCurrentTaskID: Int?
    private var lastPastTaskID: Int?
    private var pastWaitingSince: Double = 0
    private var lastPublishedBubbleText: String?
    private var lastSignal: ContextSignal?
    private var lastSignalAt: Double = 0
    private var lastFrontPID: pid_t = 0
    private var revealPointer = CGPoint.zero
    private var idleHidden = false
    private var catYielded = false

    let statusSubmenu: NSMenu = {
        let menu = NSMenu(title: "刚才干嘛来着？")
        menu.autoenablesItems = false
        return menu
    }()

    var panel: PassivePanel { canvas.panel }
    var isOrbitVisible: Bool { canvas.isVisible }

    @Published private(set) var snapshot: ContextSnapshot = .empty
    @Published private(set) var phase: HUDPhase = .folded
    @Published private(set) var demo = false
    @Published private(set) var trusted = false

    @Published var titles: Bool {
        didSet {
            guard oldValue != titles else { return }
            diagnostics.stop()
            defaults.set(titles, forKey: "thread.titles")
            trusted = titles && AXIsProcessTrusted()
            eventSource.setTitlesEnabled(titles)
            clear()
        }
    }

    @Published var left: Bool {
        didSet {
            guard oldValue != left else { return }
            defaults.set(left, forKey: "thread.left")
            if phase == .open { renderOrbit(animated: false) }
        }
    }

    /// 收拢后是否用小灰猫原本的手绘对话框轻声助记「过去做的事」（默认开启）。
    @Published var pastBubbleReminder: Bool {
        didSet {
            guard oldValue != pastBubbleReminder else { return }
            defaults.set(pastBubbleReminder, forKey: "thread.pastBubbleReminder")
            syncFoldedPastBubble(now: ProcessInfo.processInfo.systemUptime)
        }
    }

    // MARK: - V1.9 模型大脑设置（全部走 @Published，绝不写入 API 密钥到 UserDefaults）

    @Published var modelBaseURL: String {
        didSet {
            guard oldValue != modelBaseURL else { return }
            defaults.set(modelBaseURL, forKey: "thread.model.baseURL")
            refreshStoredKeyFlag()
            syncSemanticConfig()
        }
    }

    @Published var modelName: String {
        didSet {
            guard oldValue != modelName else { return }
            defaults.set(modelName, forKey: "thread.model.name")
            syncSemanticConfig()
        }
    }

    @Published var trafficMode: ModelTrafficMode {
        didSet {
            guard oldValue != trafficMode else { return }
            defaults.set(trafficMode.rawValue, forKey: "thread.model.trafficMode")
            syncSemanticConfig()
            if trafficMode != .off && started && !demo && snapshot.current != nil {
                submitToSemanticWorker(snapshot: snapshot, signal: lastSignal)
            }
        }
    }

    @Published var apiKeyDraft: String = ""
    @Published private(set) var hasStoredAPIKey: Bool = false
    @Published private(set) var modelTesting: Bool = false
    @Published private(set) var modelTestStatus: String = ""
    @Published private(set) var modelTestOK: Bool? = nil
    @Published private(set) var usageStats: SemanticUsageStats = .empty
    @Published var showPayloadPreview: Bool = false
    @Published private(set) var previewPayloadText: String = ""

    var currentSemanticConfig: SemanticServiceConfig {
        SemanticServiceConfig(
            baseURL: modelBaseURL,
            model: modelName,
            trafficMode: trafficMode
        )
    }

    init(
        companion: CompanionStage? = nil,
        bubbles: BubbleOutput? = nil,
        defaults: UserDefaults = .standard,
        openSettings: @escaping () -> Void = {},
        coveredDisplays: @escaping @MainActor () -> Set<CGDirectDisplayID> = { PetFullscreenMonitor.coveredDisplays() },
        useKeychain: Bool = true
    ) {
        self.companion = companion
        self.bubbles = bubbles
        self.defaults = defaults
        self.openSettingsAction = openSettings
        self.displayCoverage = coveredDisplays
        self.useKeychain = useKeychain
        self.titles = defaults.bool(forKey: "thread.titles")
        self.left = defaults.bool(forKey: "thread.left")
        self.pastBubbleReminder = defaults.object(forKey: "thread.pastBubbleReminder") as? Bool ?? true

        let defaultCfg = SemanticServiceConfig()
        self.modelBaseURL = defaults.string(forKey: "thread.model.baseURL") ?? defaultCfg.baseURL
        self.modelName = defaults.string(forKey: "thread.model.name") ?? defaultCfg.model
        let rawMode = defaults.string(forKey: "thread.model.trafficMode") ?? defaultCfg.trafficMode.rawValue
        self.trafficMode = ModelTrafficMode(rawValue: rawMode) ?? .off

        super.init()
        statusSubmenu.delegate = self
        refreshStoredKeyFlag()
    }

    func start() {
        guard !started else { return }
        started = true
        trusted = titles && AXIsProcessTrusted()
        phase = .folded

        companion?.onHUDInterrupted = { [weak self] in
            // 尊重用户手动拖走小灰猫，不强行抓回
            self?.catYielded = true
        }
        companion?.contextMenuProvider = { [weak self] in
            self?.buildCompanionContextMenuItems() ?? []
        }

        syncSemanticConfig()
        installObservers()
        rebuildStatusSubmenu()

        eventSource.start(titlesEnabled: titles) { [weak self] signal in
            Task { @MainActor [weak self] in
                self?.handleContextSignal(signal)
            }
        }
        syncFrontmostTargetApp(trigger: .activation)

        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() {
        guard started else { return }
        started = false
        diagnostics.stop()
        removeObservers()
        stopPointerTimer()
        cancelCadenceTasks()
        loopTask?.cancel(); loopTask = nil
        modelTestTask?.cancel(); modelTestTask = nil
        eventSource.stop()

        demo = false
        demoStart = nil
        lastCurrentTaskID = nil
        lastPastTaskID = nil
        lastSignal = nil
        lastFrontPID = 0
        catYielded = false
        phase = .folded

        withdrawPastBubble()
        companion?.onHUDInterrupted = {}
        companion?.contextMenuProvider = nil
        _ = companion?.followHUD(center: nil, left: left, emphasis: false, scale: 1)

        canvas.shutdown()
        Task { [engine, semantic] in
            await semantic.cancelPending()
            _ = await engine.reset()
        }
        snapshot = .empty
    }

    /// 主动展开大半径手绘星轨（例如右键小灰猫或菜单栏点选）。
    func bloomOrbit() {
        guard started else { return }
        cancelCadenceTasks()
        catYielded = false
        enterOpenPhase(scheduleFold: !demo, animated: true)
    }

    /// 主动收拢星轨，归还小灰猫原本对话框助记。
    func foldOrbit() {
        guard started else { return }
        cancelCadenceTasks()
        enterFoldedPhase(animated: true, now: ProcessInfo.processInfo.systemUptime)
    }

    func toggleDemo() {
        revision &+= 1
        cancelCadenceTasks()
        demo.toggle()
        catYielded = false
        let now = ProcessInfo.processInfo.systemUptime
        if demo {
            demoStart = now
            Task { [semantic] in await semantic.cancelPending() }
            snapshot = HUDRehearsal.snapshot(0)
            lastCurrentTaskID = snapshot.current?.id
            lastPastTaskID = snapshot.primaryReturn?.id
            pastWaitingSince = now
            enterOpenPhase(scheduleFold: false, animated: true)
        } else {
            demoStart = nil
            Task { [weak self] in
                guard let self else { return }
                let live = await self.engine.currentSnapshot()
                guard !self.demo else { return }
                let ts = ProcessInfo.processInfo.systemUptime
                self.snapshot = live
                self.lastCurrentTaskID = live.current?.id
                self.trackPastTimestamp(live, now: ts)
                self.enterFoldedPhase(animated: true, now: ts)
            }
        }
        rebuildStatusSubmenu()
    }

    func clear() {
        revision &+= 1
        cancelCadenceTasks()
        lastCurrentTaskID = nil
        lastPastTaskID = nil
        lastSignal = nil
        withdrawPastBubble()
        Task { [weak self, engine, semantic] in
            await semantic.cancelPending()
            let empty = await engine.reset()
            guard let self, !self.demo else { return }
            self.snapshot = empty
            self.enterFoldedPhase(animated: false, now: ProcessInfo.processInfo.systemUptime)
            self.rebuildStatusSubmenu()
        }
    }

    // MARK: - V1.9 用户就地一秒纠偏（用户裁决永久高于模型）

    func correctContext(_ correction: UserCorrection) {
        guard started, !demo else { return }
        let now = ProcessInfo.processInfo.systemUptime
        Task { [weak self, engine, semantic] in
            await semantic.cancelPending()
            let updated = await engine.applyUserCorrection(correction, at: now)
            guard let self, self.started, !self.demo else { return }
            self.snapshot = updated
            self.lastCurrentTaskID = updated.current?.id
            self.trackPastTimestamp(updated, now: now)
            if self.phase == .open {
                if updated.current != nil {
                    self.renderOrbit(animated: false)
                } else {
                    self.enterFoldedPhase(animated: true, now: now)
                }
            } else {
                self.syncFoldedPastBubble(now: now)
            }
            self.rebuildStatusSubmenu()
        }
    }

    // MARK: - V1.9 模型大脑设置交互

    func applyLocalMagpiePreset() {
        let preset = SemanticServiceConfig.localMagpiePreset
        modelBaseURL = preset.baseURL
        modelName = preset.model
        trafficMode = preset.trafficMode
        modelTestOK = nil
        modelTestStatus = "已填入本机 Magpie（免密钥直连），点「测试连接」即可核验"
    }

    func saveAPIKey() {
        let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let ok = useKeychain ? SemanticKeychain.saveKey(trimmed, for: modelBaseURL) : true
        apiKeyDraft = ""
        refreshStoredKeyFlag()
        syncSemanticConfig()
        modelTestOK = ok ? true : false
        modelTestStatus = ok ? "API 密钥已安全存入 macOS 钥匙串" : "写入钥匙串失败，请检查钥匙串访问权限"
    }

    func clearAPIKey() {
        apiKeyDraft = ""
        if useKeychain {
            _ = SemanticKeychain.deleteKey(for: modelBaseURL)
        }
        refreshStoredKeyFlag()
        syncSemanticConfig()
        modelTestOK = nil
        modelTestStatus = "已从 macOS 钥匙串清除该服务的 API 密钥"
    }

    func testModelConnection() {
        guard !modelTesting else { return }
        modelTesting = true
        modelTestOK = nil
        modelTestStatus = "正在连接模型服务…"

        let cfg = currentSemanticConfig
        let draft = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = draft.isEmpty ? loadStoredAPIKey() : draft

        modelTestTask?.cancel()
        modelTestTask = Task { [weak self, semantic] in
            let result = await semantic.testConnection(config: cfg, apiKey: key)
            guard let self, !Task.isCancelled else { return }
            self.modelTesting = false
            self.modelTestOK = result.ok
            self.modelTestStatus = result.summary
        }
    }

    func openPayloadPreview() {
        previewPayloadText = SemanticPromptCodec.previewPayload(
            config: currentSemanticConfig,
            snapshot: snapshot,
            signal: lastSignal
        )
        showPayloadPreview = true
    }

    private func loadStoredAPIKey() -> String {
        guard useKeychain else { return "" }
        return SemanticKeychain.loadKey(for: modelBaseURL)
    }

    private func refreshStoredKeyFlag() {
        hasStoredAPIKey = useKeychain ? SemanticKeychain.hasKey(for: modelBaseURL) : false
    }

    private func syncSemanticConfig() {
        let cfg = currentSemanticConfig
        let key = loadStoredAPIKey()
        Task { [weak self, semantic] in
            await semantic.updateConfig(cfg, apiKey: key)
            let stats = await semantic.currentStats()
            guard let self else { return }
            self.usageStats = stats
        }
    }

    private func submitToSemanticWorker(snapshot snap: ContextSnapshot, signal: ContextSignal?) {
        guard started, !demo, trafficMode != .off, snap.current != nil else { return }
        let worker = semantic
        Task { [weak self] in
            let owner = self
            await worker.submit(snapshot: snap, signal: signal) { [weak owner] judgment, stats in
                Task { @MainActor in
                    guard let owner, owner.started, !owner.demo else { return }
                    owner.usageStats = stats
                    guard let judgment else { return }
                    let before = owner.snapshot
                    let after = await owner.engine.applySemanticJudgment(judgment)
                    guard !owner.demo, after != before else { return }
                    owner.applySemanticSnapshot(before: before, after: after, at: ProcessInfo.processInfo.systemUptime)
                }
            }
        }
    }

    /// 异步模型裁决回写：纯短标题润色原地静默刷新（绝不重新弹脸）；结构归并/旁瞥降权同步更新三线与气泡。
    private func applySemanticSnapshot(before: ContextSnapshot, after: ContextSnapshot, at now: Double) {
        snapshot = after
        lastCurrentTaskID = after.current?.id
        trackPastTimestamp(after, now: now)

        if phase == .open {
            if after.current != nil {
                renderOrbit(animated: false)
            } else {
                enterFoldedPhase(animated: true, now: now)
            }
        } else {
            syncFoldedPastBubble(now: now)
        }
        rebuildStatusSubmenu()
    }

    // MARK: - 采集（AXObserver 事件驱动 + 低频心跳兜底）与情绪渐进节奏

    private func tick() async {
        guard started else { return }
        let now = ProcessInfo.processInfo.systemUptime

        if let demoStart {
            let elapsed = now - demoStart
            let frame = HUDRehearsal.snapshot(elapsed)
            if frame != .empty {
                let previousID = snapshot.current?.id
                let snapshotChanged = snapshot != frame
                if snapshotChanged {
                    snapshot = frame
                    trackPastTimestamp(frame, now: now)
                    if previousID != frame.current?.id, previousID != nil, phase == .open {
                        companion?.hopHUD(returning: frame.current?.isResumed == true)
                    }
                    lastCurrentTaskID = frame.current?.id
                    rebuildStatusSubmenu()
                }
                // 演示节奏：
                // 0..14.0s 展示原版概念大圆弧星轨（未来·当下·过去三线，文字在圆圈内，小灰猫跟在主标题末尾）；
                // 14.0..20.5s 优雅收拢星轨（零空星球），小灰猫回到桌边吹起原版手绘对话框助记「过去做的事」；
                // 20.5..26.0s 柔和渐进重新展开大星轨，回到原主线！
                let wantsFolded = elapsed >= 14.0 && elapsed < 20.5
                if wantsFolded {
                    if phase != .folded {
                        enterFoldedPhase(animated: true, now: now)
                    } else {
                        syncFoldedPastBubble(now: now)
                    }
                } else {
                    if phase != .open {
                        enterOpenPhase(scheduleFold: false, animated: true)
                    } else if snapshotChanged {
                        renderOrbit(animated: false)
                    }
                }
                return
            }
            toggleDemo()
            return
        }

        let idle = [
            CGEventType.mouseMoved, .keyDown, .scrollWheel,
            .leftMouseDown, .leftMouseDragged, .rightMouseDown
        ]
        .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
        .min() ?? 0

        if idle >= 120 {
            if !idleHidden {
                idleHidden = true
                cancelCadenceTasks()
                hideOrbitAndReleaseCat(animated: false)
                withdrawPastBubble()
            }
            _ = await engine.observe(nil, pid: nil, bundleID: nil, at: now)
            if idle >= 600 && snapshot.current != nil {
                clear()
            }
            return
        } else if idleHidden {
            idleHidden = false
            if phase == .folded {
                syncFoldedPastBubble(now: now)
            }
        }

        let permission = titles && AXIsProcessTrusted()
        if trusted != permission {
            trusted = permission
            if !permission {
                clear()
                return
            }
            eventSource.setTitlesEnabled(true)
            syncFrontmostTargetApp(trigger: .activation)
            return
        }

        // 持续停留在收拢态时，随时间推移渐进更新小灰猫对话框里的「过去」助记语气
        if phase == .folded {
            syncFoldedPastBubble(now: now)
        }

        // 心跳兜底：待确认阶段每秒推进一次，稳态仅每 3 秒轻核对一次（绝不高频空转）
        let front = NSWorkspace.shared.frontmostApplication
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier

        guard let front else {
            let updated = await engine.observe(nil, pid: nil, bundleID: nil, at: now)
            applyLiveSnapshot(updated, signal: nil, at: now)
            return
        }
        if front.processIdentifier == ownPID || (ownBundle != nil && front.bundleIdentifier == ownBundle) {
            return
        }

        guard front.activationPolicy == .regular, let appName = front.localizedName else {
            let updated = await engine.observe(nil, pid: nil, bundleID: nil, at: now)
            applyLiveSnapshot(updated, signal: nil, at: now)
            return
        }

        let pid = front.processIdentifier
        if pid != lastFrontPID {
            lastFrontPID = pid
            eventSource.setTargetApp(pid: pid, bundleID: front.bundleIdentifier, appName: appName)
            eventSource.sampleNow(pid: pid, bundleID: front.bundleIdentifier, appName: appName, trigger: .activation)
            return
        }

        let needsPromptTick = snapshot.candidate != nil || (now - lastSignalAt) < 3.5
        let heartbeatInterval = needsPromptTick ? 0.95 : 2.95
        if (now - lastSignalAt) >= heartbeatInterval {
            eventSource.sampleNow(pid: pid, bundleID: front.bundleIdentifier, appName: appName, trigger: .heartbeat)
        }
    }

    private func syncFrontmostTargetApp(trigger: ContextSignal.Trigger) {
        guard started, !demo else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.processIdentifier != ownPID,
              !(ownBundle != nil && front.bundleIdentifier == ownBundle),
              front.activationPolicy == .regular,
              let appName = front.localizedName else {
            return
        }
        let pid = front.processIdentifier
        lastFrontPID = pid
        eventSource.setTargetApp(pid: pid, bundleID: front.bundleIdentifier, appName: appName)
        eventSource.sampleNow(pid: pid, bundleID: front.bundleIdentifier, appName: appName, trigger: trigger)
    }

    private func handleContextSignal(_ signal: ContextSignal) {
        guard started, !demo, !idleHidden else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundle = Bundle.main.bundleIdentifier
        if signal.pid == ownPID || (ownBundle != nil && signal.bundleID == ownBundle) {
            return
        }

        let permission = titles && AXIsProcessTrusted()
        if titles && !permission {
            return
        }

        // 若前台已经切走，抛弃旧进程的异步 AX 回调
        if let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           frontPID != ownPID,
           signal.pid > 0,
           signal.pid != frontPID {
            return
        }

        lastSignalAt = signal.timestamp
        let generation = revision
        Task { [weak self, engine] in
            let updated = await engine.observeSignal(signal)
            guard let self, self.started, !self.demo, self.revision == generation else { return }
            self.applyLiveSnapshot(updated, signal: signal, at: signal.timestamp)
        }
    }

    /// 情绪渐进调度：绝不在切窗第 0 秒突脸！
    /// 仅当新任务在引擎中确认坐实后，再给一段温柔的沉淀呼吸期（1.0s），随后柔和淡入大星轨；
    /// 同步将稳定快照送给异步模型大脑做跨应用归并与短标题提炼。
    private func applyLiveSnapshot(_ updated: ContextSnapshot, signal: ContextSignal?, at now: Double) {
        let oldSnapshot = snapshot
        let currentChanged = updated.current?.id != oldSnapshot.current?.id
        let structuralChanged = updated.structuralRevision != oldSnapshot.structuralRevision
        let meaningfulChange = updated != oldSnapshot

        snapshot = updated
        if let signal {
            lastSignal = signal
        }
        trackPastTimestamp(updated, now: now)

        if (currentChanged || structuralChanged) && updated.current != nil {
            submitToSemanticWorker(snapshot: updated, signal: signal ?? lastSignal)
        }

        if currentChanged && updated.current != nil {
            catYielded = false
            let wasAlreadyShowingTask = oldSnapshot.current != nil
            let returning = updated.current?.isResumed == true
            if phase == .open {
                // 星轨已展开：直接更新圈内三线，小灰猫轻跳庆祝变轨，重置收拢倒计时
                renderOrbit(animated: false)
                if wasAlreadyShowingTask && !catYielded {
                    companion?.hopHUD(returning: returning)
                }
                scheduleAutoFold()
            } else if updated.primaryReturn != nil || !wasAlreadyShowingTask {
                // 星轨处于收拢态：绝不瞬间突脸！沉淀 1.0 秒确认心流稳住后，0.65s 渐进浮现大星轨！
                scheduleGradualReveal(forTaskID: updated.current?.id, hopOnArrive: wasAlreadyShowingTask, returning: returning)
            }
        } else if meaningfulChange {
            if phase == .open {
                renderOrbit(animated: false)
            } else {
                syncFoldedPastBubble(now: now)
            }
        } else if phase == .folded {
            syncFoldedPastBubble(now: now)
        }

        lastCurrentTaskID = updated.current?.id
        if meaningfulChange {
            rebuildStatusSubmenu()
        }
    }

    private func trackPastTimestamp(_ snap: ContextSnapshot, now: Double) {
        let pastID = snap.primaryReturn?.id
        if pastID != lastPastTaskID {
            lastPastTaskID = pastID
            pastWaitingSince = pastID == nil ? 0 : now
        }
    }

    private func scheduleGradualReveal(forTaskID expectedID: Int?, hopOnArrive: Bool, returning: Bool) {
        revealDelayTask?.cancel()
        revealDelayTask = Task { [weak self] in
            // 情绪渐进缓冲：等待用户在新窗口真正进入状态（引擎 2.0s 确认 + 1.0s 沉淀 = 约 3s 后浮现）
            try? await Task.sleep(for: .milliseconds(1000))
            guard let self, !Task.isCancelled, self.started, !self.demo, !self.idleHidden else { return }
            guard self.snapshot.current?.id == expectedID, self.snapshot.current != nil else { return }
            self.enterOpenPhase(scheduleFold: true, animated: true)
            if hopOnArrive && !self.catYielded {
                self.companion?.hopHUD(returning: returning)
            }
        }
    }

    private func scheduleAutoFold() {
        foldTask?.cancel()
        foldTask = nil
        guard !demo else { return }
        foldTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(6500))
            guard let self, !Task.isCancelled, self.started, !self.demo else { return }
            self.enterFoldedPhase(animated: true, now: ProcessInfo.processInfo.systemUptime)
        }
    }

    // MARK: - 两态切换（大圆弧展开 ↔ 小灰猫原对话框助记）

    private func enterOpenPhase(scheduleFold: Bool, animated: Bool) {
        revealDelayTask?.cancel(); revealDelayTask = nil
        phase = .open
        revealPointer = NSEvent.mouseLocation
        canvas.setSoftYield(false)
        // 展开大星轨时立刻收起「过去」气泡，让小灰猫干干净净跟在主标题末尾
        withdrawPastBubble()
        renderOrbit(animated: animated)
        if scheduleFold {
            scheduleAutoFold()
        } else {
            foldTask?.cancel(); foldTask = nil
        }
        rebuildStatusSubmenu()
    }

    private func enterFoldedPhase(animated: Bool, now: Double) {
        foldTask?.cancel(); foldTask = nil
        phase = .folded
        hideOrbitAndReleaseCat(animated: animated)
        syncFoldedPastBubble(now: now)
        rebuildStatusSubmenu()
    }

    // MARK: - 收拢态：用小灰猫原本的手绘漫画对话框提示「过去做的事」（零空星球！）

    /// 按离开过去主线的时长情绪渐进生成「天然两行」对话框文案：
    /// 第 1 行极短情绪引子，第 2 行优先使用模型提炼短标题，兜底语义精简至 ≤ 7.5 视觉字宽，绝不折词！
    static func pastBubbleMessage(for task: ContextTask, waitingSeconds: Double) -> String {
        let short = HUDLayout.compactTitle(task.displayTitle, maxUnits: 7.5)
        if waitingSeconds >= 300 {
            return "慢慢嚟\n\(short)"
        }
        if waitingSeconds >= 120 {
            return "还记得吗\n\(short)"
        }
        return "↩ 刚才\n\(short)"
    }

    private func syncFoldedPastBubble(now: Double) {
        guard started, !idleHidden, phase == .folded, pastBubbleReminder,
              let past = snapshot.primaryReturn else {
            withdrawPastBubble()
            return
        }
        let waited = pastWaitingSince > 0 ? max(0, now - pastWaitingSince) : 0
        let text = Self.pastBubbleMessage(for: past, waitingSeconds: waited)
        guard text != lastPublishedBubbleText else { return }
        lastPublishedBubbleText = text
        let msg = BubbleMessage(id: "past", title: "", message: text, seconds: 0, recovering: false)
        bubbles?.publish(BubbleSnapshot(alerts: [msg], ongoingIDs: [msg.id], enabled: true))
    }

    private func withdrawPastBubble() {
        guard lastPublishedBubbleText != nil else { return }
        lastPublishedBubbleText = nil
        bubbles?.publish(BubbleSnapshot(alerts: [], ongoingIDs: [], enabled: false))
    }

    // MARK: - 渲染管线（圆圈内大字 × 小灰猫跟在标题末尾）

    private func renderOrbit(animated: Bool) {
        guard started, !idleHidden, phase == .open, snapshot.current != nil else {
            hideOrbitAndReleaseCat(animated: false)
            return
        }
        guard let screen = resolvedWorkScreen() else {
            hideOrbitAndReleaseCat(animated: false)
            return
        }

        let covered = displayCoverage()
        if covered.contains(PetFullscreenMonitor.displayID(screen)) {
            hideOrbitAndReleaseCat(animated: false)
            return
        }

        let canvasFrame = HUDLayout.frame(in: screen.visibleFrame, left: left)
        let animateStars = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let orbitView = HUDOrbitView(
            snapshot: snapshot,
            left: left,
            demo: demo,
            animateStars: animateStars
        )
        var hasher = Hasher()
        hasher.combine(snapshot.revision)
        hasher.combine(snapshot.structuralRevision)
        hasher.combine(snapshot.current?.id)
        hasher.combine(snapshot.current?.displayTitle)
        hasher.combine(snapshot.primaryReturn?.id)
        hasher.combine(snapshot.primaryReturn?.displayTitle)
        hasher.combine(snapshot.candidate?.id)
        hasher.combine(snapshot.candidate?.displayTitle)
        hasher.combine(left)
        hasher.combine(demo)
        hasher.combine(animateStars)
        canvas.show(content: orbitView, frame: canvasFrame, animated: animated, signature: hasher.finalize(), fromLeft: left)

        positionCompanionAtTitleEnd(canvasFrame: canvasFrame)
        startPointerTimerIfNeeded()
    }

    private func positionCompanionAtTitleEnd(canvasFrame: CGRect) {
        guard !catYielded, let companion, let current = snapshot.current,
              let perch = HUDLayout.companionPerch(phase: .open, left: left, title: current.displayTitle, taskID: current.id) else {
            return
        }
        let sx = canvasFrame.width / HUDLayout.baseSize.width
        let sy = canvasFrame.height / HUDLayout.baseSize.height
        let screenCenter = CGPoint(
            x: canvasFrame.minX + perch.center.x * sx,
            y: canvasFrame.maxY - perch.center.y * sy
        )
        let rawFactor = perch.scale * min(sx, sy)
        // 标准屏幕下对齐 1.0x 原生像素网格，避免飞行全程触发 60Hz 窗口缩放重绘，纯 GPU 平移零卡顿
        let factor: CGFloat = abs(rawFactor - 1.0) <= 0.16 ? 1.0 : rawFactor
        _ = companion.followHUD(center: screenCenter, left: left, emphasis: false, scale: factor)
    }

    private func hideOrbitAndReleaseCat(animated: Bool) {
        stopPointerTimer()
        canvas.hide(animated: animated)
        _ = companion?.followHUD(center: nil, left: left, emphasis: false, scale: 1)
    }

    // MARK: - 指针移近极致透视（退透至 0.06，绝不挡屏幕）

    private func startPointerTimerIfNeeded() {
        guard pointerTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.evaluatePointerSoftYield()
            }
        }
        timer.tolerance = 0.005
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
    }

    private func stopPointerTimer() {
        pointerTimer?.invalidate()
        pointerTimer = nil
    }

    private func evaluatePointerSoftYield() {
        guard canvas.isVisible else { return }
        if demo {
            canvas.setSoftYield(false)
            return
        }
        let pointer = NSEvent.mouseLocation
        let movedEnough = hypot(pointer.x - revealPointer.x, pointer.y - revealPointer.y) >= 8
        let zone = HUDLayout.softYieldRegion(in: canvas.frame)
        canvas.setSoftYield(zone.contains(pointer) && movedEnough)
    }

    private func resolvedWorkScreen() -> NSScreen? {
        router.workingScreen() ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func cancelCadenceTasks() {
        revealDelayTask?.cancel(); revealDelayTask = nil
        foldTask?.cancel(); foldTask = nil
    }

    // MARK: - 系统事件监听

    private func installObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        let activation = ws.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.syncFrontmostTargetApp(trigger: .activation)
            }
        }
        let space = ws.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.phase == .open { self?.renderOrbit(animated: false) }
            }
        }
        workspaceObservers = [activation, space]

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.phase == .open { self?.renderOrbit(animated: false) }
            }
        }
    }

    private func removeObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers { ws.removeObserver(observer) }
        workspaceObservers.removeAll()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
    }

    // MARK: - 极简菜单栏与小灰猫右键菜单（含一秒纠偏）

    func menuWillOpen(_ menu: NSMenu) {
        rebuildStatusSubmenu()
    }

    private func makeCorrectionMenuItem() -> NSMenuItem? {
        guard !demo, snapshot.current != nil || snapshot.primaryReturn != nil else { return nil }
        let parent = NSMenuItem(title: "刚才判断错了", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: "刚才判断错了")
        sub.autoenablesItems = false

        let sameItem = NSMenuItem(title: "和上一件是同一件事", action: #selector(menuCorrectSameAsPast), keyEquivalent: "")
        sameItem.target = self
        sameItem.isEnabled = (snapshot.current != nil && snapshot.primaryReturn != nil)
        sub.addItem(sameItem)

        let doneItem = NSMenuItem(title: "刚才那件已经做完了", action: #selector(menuCorrectPastCompleted), keyEquivalent: "")
        doneItem.target = self
        doneItem.isEnabled = (snapshot.primaryReturn != nil)
        sub.addItem(doneItem)

        let sideItem = NSMenuItem(title: "临时看一眼，别算主线", action: #selector(menuCorrectDistraction), keyEquivalent: "")
        sideItem.target = self
        sideItem.isEnabled = (snapshot.current != nil)
        sub.addItem(sideItem)

        parent.submenu = sub
        return parent
    }

    private func rebuildStatusSubmenu() {
        statusSubmenu.removeAllItems()

        let bloomItem = NSMenuItem(
            title: phase == .open ? "收拢为墨咕对话框" : "展开未来·当下·过去星轨",
            action: #selector(menuToggleBloom),
            keyEquivalent: ""
        )
        bloomItem.target = self
        statusSubmenu.addItem(bloomItem)

        if let correctionItem = makeCorrectionMenuItem() {
            statusSubmenu.addItem(correctionItem)
        }

        let demoItem = NSMenuItem(
            title: demo ? "结束 26 秒星轨演示" : "播放 26 秒星轨演示",
            action: #selector(menuToggleDemo),
            keyEquivalent: ""
        )
        demoItem.target = self
        statusSubmenu.addItem(demoItem)

        statusSubmenu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "「刚才干嘛来着？」设置…",
            action: #selector(menuOpenSettings),
            keyEquivalent: ""
        )
        settingsItem.target = self
        statusSubmenu.addItem(settingsItem)
    }

    private func buildCompanionContextMenuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []

        let bloomItem = NSMenuItem(
            title: phase == .open ? "收拢为墨咕对话框" : "展开星轨（刚才干嘛来着？）",
            action: #selector(menuToggleBloom),
            keyEquivalent: ""
        )
        bloomItem.target = self
        items.append(bloomItem)

        if let correctionItem = makeCorrectionMenuItem() {
            items.append(correctionItem)
        }

        let demoItem = NSMenuItem(
            title: demo ? "结束演示" : "播放星轨演示",
            action: #selector(menuToggleDemo),
            keyEquivalent: ""
        )
        demoItem.target = self
        items.append(demoItem)

        let settingsItem = NSMenuItem(
            title: "「刚才干嘛来着？」设置…",
            action: #selector(menuOpenSettings),
            keyEquivalent: ""
        )
        settingsItem.target = self
        items.append(settingsItem)

        return items
    }

    @objc private func menuToggleBloom() {
        if phase == .open { foldOrbit() } else { bloomOrbit() }
    }
    @objc private func menuToggleDemo() { toggleDemo() }
    @objc private func menuOpenSettings() { openSettingsAction() }
    @objc private func menuCorrectSameAsPast() { correctContext(.sameAsPast) }
    @objc private func menuCorrectPastCompleted() { correctContext(.pastCompleted) }
    @objc private func menuCorrectDistraction() { correctContext(.currentIsDistraction) }
}

struct ThreadSettings: View {
    @ObservedObject var thread: MokukuThread

    var body: some View {
        SettingsForm {
            Section("刚才干嘛来着？（Thread 手绘星轨）") {
                Picker("停靠侧翼", selection: $thread.left) {
                    Text("右侧大圆弧").tag(false)
                    Text("左侧大圆弧").tag(true)
                }

                Toggle("收拢后用墨咕对话框助记「过去做的事」", isOn: $thread.pastBubbleReminder)
                Toggle("按窗口标题识别跨应用任务", isOn: $thread.titles)

                if thread.titles && !thread.trusted {
                    Button("打开辅助功能设置…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    }
                }

                Text("情绪渐进、绝不切窗瞬间突脸：切入新主线沉淀片刻后，大半径手绘圆弧缓缓浮现，把「未来 · 当下 · 过去」三件主线抱在圆圈内，墨咕稳坐标题末尾；收拢后不留空星球，交由墨咕原本的手绘对话框轻声助记刚才的事。100% 鼠标穿透，移近退透至 0.06。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("模型大脑（OpenAI 兼容接口）") {
                Picker("调用频率", selection: $thread.trafficMode) {
                    ForEach(ModelTrafficMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }

                Text(thread.trafficMode.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)

                TextField("服务地址", text: $thread.modelBaseURL, prompt: Text("http://127.0.0.1:3425/v1"))
                TextField("模型名称", text: $thread.modelName, prompt: Text("group/bg-worker"))

                HStack(spacing: 8) {
                    SecureField(
                        thread.hasStoredAPIKey ? "API 密钥（已存入钥匙串，输入新值可覆盖）" : "API 密钥（本机回环可留空）",
                        text: $thread.apiKeyDraft
                    )
                    Button("保存") { thread.saveAPIKey() }
                        .disabled(thread.apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if thread.hasStoredAPIKey {
                        Button("清除") { thread.clearAPIKey() }
                    }
                }

                HStack(spacing: 10) {
                    Button("填入本机 Magpie") { thread.applyLocalMagpiePreset() }
                    Button(thread.modelTesting ? "测试中…" : "测试连接") { thread.testModelConnection() }
                        .disabled(thread.modelTesting)
                    Button("预览发送内容") { thread.openPayloadPreview() }
                }

                Text(thread.usageStats.compactSummary)
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if !thread.modelTestStatus.isEmpty {
                    Text(thread.modelTestStatus)
                        .font(.callout)
                        .foregroundStyle(thread.modelTestOK == false ? Color.red : (thread.modelTestOK == true ? Color.green : Color.secondary))
                }

                Text("仅发送窗口标题、当前分区、脱敏文件名与最近 3 条任务，绝不截图或上传密码框与无痕窗口；密钥仅存 macOS 钥匙串。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("星轨演示") {
                Button(thread.demo ? "结束演示" : "播放 26 秒星轨演示") { thread.toggleDemo() }
                Text("依次展示大半径圆圈内「未来·当下·过去」三线星轨、墨咕跟在标题末尾，以及优雅收拢交给墨咕原本对话框的过程。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            HUDDiagnosticSection(session: thread.diagnostics, titles: thread.titles)
        }
        .sheet(isPresented: $thread.showPayloadPreview) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("将发送给模型的最小上下文 JSON")
                        .font(.headline)
                    Spacer()
                    Button("关闭") { thread.showPayloadPreview = false }
                        .keyboardShortcut(.cancelAction)
                }
                Text("以下为实时脱敏负载预览：绝不包含 API 密钥、屏幕截图或密码框内容。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(verbatim: thread.previewPayloadText)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25), lineWidth: 1))
            }
            .padding(18)
            .frame(width: 540, height: 420)
        }
    }
}
