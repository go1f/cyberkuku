import AppKit
import SwiftUI
import ApplicationServices
import UniformTypeIdentifiers

/// 「刚才干嘛来着？」（Thread）主控（事件驱动感知 × 跨插件共鸣 × 长期主线记忆 × 在线语义大脑）：
/// - 100% 鼠标穿透纯抬头显示，不贪婪拦截点击，移近即退透至 0.06；
/// - 后台独立线程 `AXObserver` 事件驱动深度感知窗口标题、焦点分区、脱敏路径、网页主域与结构线索，针对飞书/通知/来电做深度提纯；
/// - 打通「眼睛（坐姿）」与「脑子（Thread）」跨插件共鸣：离座归来自动递线头、深度心流错峰自检、疲态脑雾粤语轻提醒；
/// - 长期本地「墨咕记忆机制」：在不限量模式下高强度理解焦点并提炼忙碌主线与分应用省流规则，后续毫秒级本地清洗省 token；
/// - 严格默认关闭的「用户体验计划」：仅在用户主动开启后收集强脱敏规则/结构样本，支持实时预览、本地导出 JSON 与一键清空。
@MainActor
final class MokukuThread: NSObject, ObservableObject, NSMenuDelegate {
    static var testStorageDirectory: URL?

    static var registration: ExtensionRegistration {
        ExtensionRegistration(
            id: "thread",
            title: "刚才干嘛来着？",
            detail: "情绪渐进的手绘漫画大星轨（Thread），打通坐姿共鸣、飞书深度优化、长期主线记忆与分应用省流规则。",
            symbol: "sparkles",
            builtIn: true
        ) { context in
            let testDir = MokukuThread.testStorageDirectory
            let thread = MokukuThread(
                companion: context.companion,
                bubbles: context.bubbles,
                presence: context.presence,
                openSettings: context.openSettings,
                memoryStorageURL: testDir?.appendingPathComponent("thread-memory.json"),
                telemetryStorageURL: testDir?.appendingPathComponent("experience-telemetry.json"),
                attentionStorageURL: testDir?.appendingPathComponent("attention-ledger.json")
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
    let presence: CompanionPresenceHub
    let memoryStore: ThreadMemoryStore
    let telemetryStore: ExperienceTelemetryStore
    let attentionLedger: AttentionLedger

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
    private var fatigueBubbleClearTask: Task<Void, Never>?
    private var modelTestTask: Task<Void, Never>?
    private var pointerTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenObserver: NSObjectProtocol?

    private var revision = 0
    private var demoStart: Double?
    private var lastCurrentTaskID: Int?
    private var lastPastTaskID: Int?
    private var pastWaitingSince: Double = 0
    private var lastTaskStartedAt: Double = 0
    private var lastFocusFlushAt: Double = 0
    private var lastWasSeated: Bool = true
    private var lastPublishedBubbleText: String?
    private var lastSignal: ContextSignal?
    private var lastEnrichment: SignalEnrichment?
    private var lastLocalRuleMatched = false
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

    // MARK: - V2.2 长期记忆、省流规则与严格 Opt-In 用户体验计划（全 @Published，零 @State）

    @Published private(set) var memorySnapshot: ThreadMemorySnapshot = .empty
    @Published private(set) var fourLensSummary: FourLensSummary = .empty
    @Published private(set) var activeResonanceAside: String? = nil
    @Published var telemetryLevel: ExperienceTelemetryLevel {
        didSet {
            guard oldValue != telemetryLevel else { return }
            defaults.set(telemetryLevel.rawValue, forKey: "thread.telemetry.level")
            telemetryExportStatus = ""
            let nextLevel = telemetryLevel
            Task { [weak self, telemetryStore] in
                await telemetryStore.setLevel(nextLevel)
                let summary = await telemetryStore.statsSummary()
                guard let self else { return }
                self.telemetrySummary = summary
            }
        }
    }
    @Published private(set) var telemetrySummary: String = "用户体验计划已关闭（本机零收集）"
    @Published var showTelemetryPreview: Bool = false
    @Published private(set) var telemetryPreviewText: String = ""
    @Published private(set) var telemetryExportStatus: String = ""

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
        presence: CompanionPresenceHub? = nil,
        defaults: UserDefaults = .standard,
        openSettings: @escaping () -> Void = {},
        coveredDisplays: @escaping @MainActor () -> Set<CGDirectDisplayID> = { PetFullscreenMonitor.coveredDisplays() },
        useKeychain: Bool = true,
        memoryStorageURL: URL? = nil,
        telemetryStorageURL: URL? = nil,
        attentionStorageURL: URL? = nil
    ) {
        self.companion = companion
        self.bubbles = bubbles
        self.presence = presence ?? CompanionPresenceHub(defaults: defaults)
        self.memoryStore = ThreadMemoryStore(storageURL: memoryStorageURL)
        self.telemetryStore = ExperienceTelemetryStore(storageURL: telemetryStorageURL)
        self.attentionLedger = AttentionLedger(storageURL: attentionStorageURL)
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

        let rawTelemetry = defaults.string(forKey: "thread.telemetry.level") ?? ExperienceTelemetryLevel.off.rawValue
        self.telemetryLevel = ExperienceTelemetryLevel(rawValue: rawTelemetry) ?? .off

        super.init()
        statusSubmenu.delegate = self
        refreshStoredKeyFlag()
        let initialTelemetry = self.telemetryLevel
        Task { [weak self, memoryStore, telemetryStore, attentionLedger] in
            await telemetryStore.setLevel(initialTelemetry)
            let memSnap = await memoryStore.snapshot()
            let telSummary = await telemetryStore.statsSummary()
            let lens = await attentionLedger.todaySummary()
            guard let self else { return }
            self.memorySnapshot = memSnap
            self.telemetrySummary = telSummary
            self.fourLensSummary = lens
        }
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

        presence.setBrainConnected(true)
        presence.setEventHandler(id: "thread.main") { [weak self] event in
            self?.handlePresenceEvent(event)
        }

        syncSemanticConfig()
        refreshMemoryAndTelemetryUI()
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
        flushActiveFocusDuration(upTo: ProcessInfo.processInfo.systemUptime, force: true)
        started = false
        diagnostics.stop()
        removeObservers()
        stopPointerTimer()
        cancelCadenceTasks()
        fatigueBubbleClearTask?.cancel(); fatigueBubbleClearTask = nil
        loopTask?.cancel(); loopTask = nil
        modelTestTask?.cancel(); modelTestTask = nil
        eventSource.stop()

        presence.setEventHandler(id: "thread.main", handler: nil)
        presence.setBrainConnected(false)

        demo = false
        demoStart = nil
        lastCurrentTaskID = nil
        lastPastTaskID = nil
        lastTaskStartedAt = 0
        lastFocusFlushAt = 0
        lastWasSeated = true
        lastSignal = nil
        lastEnrichment = nil
        lastLocalRuleMatched = false
        activeResonanceAside = nil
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

    func setSnapshotForCheck(_ snap: ContextSnapshot) {
        snapshot = snap
        lastCurrentTaskID = snap.current?.id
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
        flushActiveFocusDuration(upTo: ProcessInfo.processInfo.systemUptime, force: true)
        revision &+= 1
        cancelCadenceTasks()
        lastCurrentTaskID = nil
        lastPastTaskID = nil
        lastTaskStartedAt = 0
        lastFocusFlushAt = 0
        lastSignal = nil
        withdrawPastBubble()
        Task { [weak self, engine, semantic, attentionLedger] in
            await semantic.cancelPending()
            let empty = await engine.reset()
            let lens = await attentionLedger.todaySummary()
            guard let self, !self.demo else { return }
            self.snapshot = empty
            self.fourLensSummary = lens
            self.enterFoldedPhase(animated: false, now: ProcessInfo.processInfo.systemUptime)
            self.rebuildStatusSubmenu()
        }
    }

    // MARK: - V1.9 用户就地一秒纠偏（用户裁决永久高于模型）

    func correctContext(_ correction: UserCorrection) {
        guard started, !demo else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let completedTaskID = (correction == .pastCompleted) ? snapshot.primaryReturn?.id : nil
        Task { [weak self, engine, semantic, telemetryStore, attentionLedger] in
            await semantic.cancelPending()
            let updated = await engine.applyUserCorrection(correction, at: now)
            if let completedTaskID {
                await attentionLedger.recordTaskCompleted(taskID: completedTaskID)
            }
            await telemetryStore.recordStats(localRuleHits: 0, userCorrections: 1)
            let summary = await telemetryStore.statsSummary()
            let lens = await attentionLedger.todaySummary()
            guard let self, self.started, !self.demo else { return }
            self.telemetrySummary = summary
            self.fourLensSummary = lens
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

    // MARK: - V2.2 跨插件共鸣（眼睛 × 脑子）事件响应

    private func handlePresenceEvent(_ event: PresenceEvent) {
        guard started, !demo else { return }
        switch event {
        case .returnedToDesk(let awaySeconds):
            // 离座归来自动递回线头：不打扰正在演示的画面，仅当手里确有未完主线时轻柔展开大星轨
            guard snapshot.current != nil else { return }
            idleHidden = false
            catYielded = false
            activeResonanceAside = InterruptionAndFeishuAnalyzer.AttentionCadence.orbitAside(
                awayReturnSeconds: awaySeconds,
                interruptedBy: .none,
                isResumed: false,
                revision: snapshot.revision
            )
            enterOpenPhase(scheduleFold: true, animated: true)

        case .fatigueBrainFog(let lateNight, _, _):
            guard !idleHidden, phase == .folded else { return }
            let text = lateNight ? "咁夜仲搏命？\n收工啦" : "脑仔过热啦\n歇一啖气？"
            lastPublishedBubbleText = text
            let msg = BubbleMessage(id: "fatigue", title: "", message: text, seconds: 0, recovering: false)
            bubbles?.publish(BubbleSnapshot(alerts: [msg], ongoingIDs: [msg.id], enabled: true))
            fatigueBubbleClearTask?.cancel()
            fatigueBubbleClearTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(8))
                guard let self, !Task.isCancelled, self.started else { return }
                self.lastPublishedBubbleText = nil
                self.syncFoldedPastBubble(now: ProcessInfo.processInfo.systemUptime)
            }

        case .flowBreakOpportunity:
            // 由眼睛侧（DiagnosticModel）在自然切窗缝隙释放推迟的下颌放松自检
            break
        }
    }

    // MARK: - V2.2 长期记忆与用户体验计划控制动作

    func refreshMemoryAndTelemetryUI() {
        Task { [weak self, memoryStore, telemetryStore, attentionLedger] in
            let memSnap = await memoryStore.snapshot()
            let telSummary = await telemetryStore.statsSummary()
            let lens = await attentionLedger.todaySummary()
            guard let self else { return }
            self.memorySnapshot = memSnap
            self.telemetrySummary = telSummary
            self.fourLensSummary = lens
        }
    }

    func clearAttentionLedger() {
        Task { [weak self, attentionLedger] in
            await attentionLedger.clearAll()
            let lens = await attentionLedger.todaySummary()
            guard let self else { return }
            self.fourLensSummary = lens
        }
    }

    func toggleAppRuleEnabled(_ enabled: Bool, id: String) {
        Task { [weak self, memoryStore] in
            await memoryStore.setRuleEnabled(enabled, id: id)
            let snap = await memoryStore.snapshot()
            guard let self else { return }
            self.memorySnapshot = snap
        }
    }

    func deleteMainlineMemory(id: String) {
        Task { [weak self, memoryStore] in
            await memoryStore.deleteMainline(id: id)
            let snap = await memoryStore.snapshot()
            guard let self else { return }
            self.memorySnapshot = snap
        }
    }

    func deleteAppRule(id: String) {
        Task { [weak self, memoryStore] in
            await memoryStore.deleteRule(id: id)
            let snap = await memoryStore.snapshot()
            guard let self else { return }
            self.memorySnapshot = snap
        }
    }

    func clearAllMemoryAndRules() {
        Task { [weak self, memoryStore] in
            await memoryStore.clearAll()
            let snap = await memoryStore.snapshot()
            guard let self else { return }
            self.memorySnapshot = snap
        }
    }

    func openTelemetryPreview() {
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.3.0"
        Task { [weak self, telemetryStore, attentionLedger] in
            let redactedLens = await attentionLedger.redactedSummary()
            let json = await telemetryStore.previewJSON(appVersion: appVersion, attentionSummary: redactedLens)
            guard let self else { return }
            self.telemetryPreviewText = json
            self.showTelemetryPreview = true
        }
    }

    func exportTelemetryPackage() {
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.3.0"
        Task { [weak self, telemetryStore, attentionLedger] in
            let redactedLens = await attentionLedger.redactedSummary()
            guard let data = try? await telemetryStore.exportData(appVersion: appVersion, attentionSummary: redactedLens) else {
                self?.telemetryExportStatus = "生成脱敏包失败"
                return
            }
            guard let self else { return }
            let panel = NSSavePanel()
            panel.title = "导出 Mokuku 脱敏体验优化包"
            panel.nameFieldStringValue = "mokuku-experience-redacted.json"
            panel.allowedContentTypes = [.json]
            panel.canCreateDirectories = true
            let response = panel.runModal()
            guard response == .OK, let destURL = panel.url else { return }
            do {
                try data.write(to: destURL, options: .atomic)
                self.telemetryExportStatus = "已导出脱敏包至 \(destURL.lastPathComponent)"
            } catch {
                self.telemetryExportStatus = "导出失败：\(error.localizedDescription)"
            }
        }
    }

    func clearTelemetryRecords() {
        Task { [weak self, telemetryStore] in
            await telemetryStore.clearAll()
            let summary = await telemetryStore.statsSummary()
            guard let self else { return }
            self.telemetrySummary = summary
            self.telemetryExportStatus = "已清空全部体验计划记录"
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
            signal: lastSignal,
            memories: Array(memorySnapshot.mainlines.prefix(6)),
            enrichment: lastEnrichment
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

    private func submitToSemanticWorker(
        snapshot snap: ContextSnapshot,
        signal: ContextSignal?,
        enrichment: SignalEnrichment? = nil,
        localRuleMatched: Bool = false
    ) {
        guard started, !demo, trafficMode != .off, snap.current != nil else { return }
        let worker = semantic
        let memStore = memoryStore
        let telStore = telemetryStore
        let effectiveEnrichment = enrichment ?? lastEnrichment
        Task { [weak self] in
            let owner = self
            let memories = await memStore.promptMemories(limit: 6)
            await worker.submit(
                snapshot: snap,
                signal: signal,
                memories: memories,
                enrichment: effectiveEnrichment,
                localRuleMatched: localRuleMatched
            ) { [weak owner] judgment, stats in
                Task { @MainActor in
                    guard let owner, owner.started, !owner.demo else { return }
                    owner.usageStats = stats
                    guard let judgment else { return }
                    let before = owner.snapshot
                    let after = await owner.engine.applySemanticJudgment(judgment)
                    // 沉淀主线长期记忆与分应用省流规则（语义润色绝不虚增 distinctEpisodes，也不影响 UI 响应速度）
                    if let currentTask = after.current {
                        let memTitle = judgment.shortTitle ?? currentTask.displayTitle
                        let summary = judgment.mainlineSummary ?? (judgment.reason.isEmpty ? "" : judgment.reason)
                        if judgment.mainlineSummary != nil || judgment.shortTitle != nil {
                            await memStore.upsertMainline(
                                shortTitle: memTitle,
                                summary: summary,
                                app: currentTask.sourceApp,
                                keywords: judgment.mainlineKeywords,
                                focusSecondsDelta: 0,
                                confidence: owner.trafficMode == .unlimited ? 0.85 : 0.72,
                                updateKind: .semanticPolish
                            )
                        }
                    }
                    if let rule = judgment.suggestedAppRule {
                        await memStore.upsertAppRule(rule)
                        await telStore.recordRuleSuggestion(rule)
                    }
                    if let sig = signal {
                        await telStore.recordSample(
                            signal: sig,
                            relation: judgment.relation.rawValue,
                            usedLocalRule: localRuleMatched
                        )
                    }
                    owner.refreshMemoryAndTelemetryUI()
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
                flushActiveFocusDuration(upTo: now, force: true)
                lastFocusFlushAt = 0
                idleHidden = true
                cancelCadenceTasks()
                hideOrbitAndReleaseCat(animated: false)
                withdrawPastBubble()
            }
            _ = await engine.observe(nil, pid: nil, bundleID: nil, at: now)
            if idle >= 600 && snapshot.current != nil {
                await attentionLedger.finalizeAllPendingAsAbandoned()
                clear()
            }
            return
        } else if idleHidden {
            idleHidden = false
            if snapshot.current != nil && presence.isSeated {
                lastFocusFlushAt = now
            }
            if phase == .folded {
                syncFoldedPastBubble(now: now)
            }
        }

        // 感知离座/回座边界：离座停表（并补结尾账），回座重新开表，绝不把离座时长算进活跃时间
        let seatedNow = presence.isSeated
        if lastWasSeated && !seatedNow {
            flushActiveFocusDuration(upTo: now, force: true)
            lastFocusFlushAt = 0
        } else if !lastWasSeated && seatedNow, snapshot.current != nil {
            lastFocusFlushAt = now
        }
        lastWasSeated = seatedNow

        // 每 30 秒滚存一次真实活跃时长，并清理超 45 分钟仍未回归的挂起打断
        if seatedNow && snapshot.current != nil && lastFocusFlushAt > 0 && (now - lastFocusFlushAt) >= 30.0 {
            flushActiveFocusDuration(upTo: now, force: false)
            Task { [weak self, attentionLedger] in
                await attentionLedger.sweepExpiredPending(at: now)
                let lens = await attentionLedger.todaySummary()
                guard let self else { return }
                self.fourLensSummary = lens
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

        // 实时向共鸣中枢汇报连续专注时长与快切频次（支撑 30 分钟深度心流错峰自检）
        let metrics = await engine.focusMetrics(at: now)
        presence.reportFocusState(
            taskID: metrics.taskID,
            continuousSeconds: metrics.continuousSeconds,
            rapidSwitchCount2Min: metrics.rapidSwitchCount2Min,
            justSwitched: false,
            at: now
        )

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
        Task { [weak self, engine, memoryStore, telemetryStore, attentionLedger] in
            let appliedRule = await memoryStore.applyLocalRule(to: signal)
            if appliedRule != nil {
                await telemetryStore.recordStats(localRuleHits: 1, userCorrections: 0)
            }
            let enrichment = InterruptionAndFeishuAnalyzer.analyze(
                bundleID: signal.bundleID,
                appName: signal.appName,
                windowTitle: signal.windowTitle,
                section: signal.section,
                documentHint: signal.documentHint,
                webHostHint: signal.webHostHint,
                clues: signal.clues
            )
            // 轨 2（事件频次）：无论是否被星轨作为微打断静默跳过，都按 15s 上升沿防抖记入打断账本！
            if enrichment.interruptionKind != .none {
                let sourceLabel = enrichment.sceneTag.isEmpty ? enrichment.interruptionKind.label : enrichment.sceneTag
                let sourceKey = "\(enrichment.interruptionKind.rawValue)|\(sourceLabel)"
                await attentionLedger.recordInterruptionEvent(
                    sourceKey: sourceKey,
                    displayLabel: sourceLabel,
                    kind: enrichment.interruptionKind,
                    at: signal.timestamp
                )
            }
            let updated = await engine.observeSignal(signal, localRule: appliedRule)
            let metrics = await engine.focusMetrics(at: signal.timestamp)
            guard let self, self.started, !self.demo, self.revision == generation else { return }
            if appliedRule != nil || enrichment.interruptionKind != .none {
                self.refreshMemoryAndTelemetryUI()
            }
            self.applyLiveSnapshot(
                updated,
                signal: signal,
                enrichment: enrichment,
                localRuleMatched: appliedRule != nil,
                metrics: metrics,
                at: signal.timestamp
            )
        }
    }

    /// 30 秒增量 / 切窗 / 离座 / 空闲 / 退出前的统一活跃时长结账入口（绝不虚增 distinctEpisodes）。
    private func flushActiveFocusDuration(upTo now: Double, force: Bool) {
        guard started, !demo, !idleHidden, presence.isSeated,
              let current = snapshot.current,
              lastFocusFlushAt > 0 else {
            return
        }
        let delta = min(120.0, max(0, now - lastFocusFlushAt))
        let minThreshold = force ? 5.0 : 25.0
        guard delta >= minThreshold else { return }
        lastFocusFlushAt = now

        let taskKey = AttentionLedger.taskKey(title: current.displayTitle, app: current.sourceApp)
        let scene = lastEnrichment?.sceneTag ?? snapshot.lastSceneTag
        let memTitle = current.displayTitle
        let memApp = current.sourceApp
        let validMemoryTitle = memTitle.count >= 2 && memTitle != memApp

        Task { [weak self, attentionLedger, memoryStore] in
            await attentionLedger.recordActiveDuration(
                key: taskKey,
                displayLabel: memTitle,
                appName: memApp,
                sceneTag: scene,
                secondsDelta: delta,
                isNewEpisode: false
            )
            if validMemoryTitle {
                await memoryStore.upsertMainline(
                    shortTitle: memTitle,
                    summary: "",
                    app: memApp,
                    keywords: [],
                    focusSecondsDelta: delta,
                    confidence: 0.65,
                    updateKind: .durationHeartbeat
                )
            }
            let lens = await attentionLedger.todaySummary()
            guard let self else { return }
            self.fourLensSummary = lens
        }
    }

    /// 情绪渐进调度（EST 粗断点 × 注意力残留 × 四轨正交观测 × 正向愉悦闭环）：
    /// 绝不在切窗第 0 秒突脸！按打断类型动态调节沉淀缓冲，回归主线时更快递回线头并给予「接返啦」正向反馈；
    /// 同步将细粒度线索与记忆送给异步模型大脑，在「不限量 · 深度记忆」模式下高强度提炼用户忙碌主线与分应用省流规则。
    private func applyLiveSnapshot(
        _ updated: ContextSnapshot,
        signal: ContextSignal?,
        enrichment: SignalEnrichment? = nil,
        localRuleMatched: Bool = false,
        metrics: FocusMetrics? = nil,
        at now: Double
    ) {
        let oldSnapshot = snapshot
        let currentChanged = updated.current?.id != oldSnapshot.current?.id
        let structuralChanged = updated.structuralRevision != oldSnapshot.structuralRevision
        let meaningfulChange = updated != oldSnapshot

        // 切窗前先用统一增量入口结清上一件主线的尾账时长
        if currentChanged, oldSnapshot.current != nil {
            flushActiveFocusDuration(upTo: now, force: true)
        }
        let focusedBeforeSwitch = lastTaskStartedAt > 0 ? max(0, now - lastTaskStartedAt) : 0

        if currentChanged || (lastTaskStartedAt == 0 && updated.current != nil) {
            lastTaskStartedAt = updated.current == nil ? 0 : now
            lastFocusFlushAt = (updated.current != nil && !idleHidden && presence.isSeated) ? now : 0
        }

        // 轨 1/3/4 事件上报 + 高风险锚点防沉海保护反哺
        if currentChanged, let newTask = updated.current {
            let newKey = AttentionLedger.taskKey(title: newTask.displayTitle, app: newTask.sourceApp)
            let newScene = enrichment?.sceneTag ?? updated.lastSceneTag
            let prevTask = oldSnapshot.current
            let returning = newTask.isResumed
            let interruptedKind = enrichment?.interruptionKind ?? updated.lastInterruptionKind
            let interruptedLabel = newScene.isEmpty ? (interruptedKind == .none ? (newTask.sourceApp.isEmpty ? "切换任务" : newTask.sourceApp) : interruptedKind.label) : newScene
            let interruptedSourceKey = "\(interruptedKind.rawValue)|\(interruptedLabel)"
            let validMemoryTitle = newTask.displayTitle.count >= 2 && newTask.displayTitle != newTask.sourceApp

            Task { [weak self, attentionLedger, memoryStore, engine] in
                await attentionLedger.recordActiveDuration(
                    key: newKey,
                    displayLabel: newTask.displayTitle,
                    appName: newTask.sourceApp,
                    sceneTag: newScene,
                    secondsDelta: 0,
                    isNewEpisode: true
                )
                if validMemoryTitle {
                    await memoryStore.upsertMainline(
                        shortTitle: newTask.displayTitle,
                        summary: "",
                        app: newTask.sourceApp,
                        keywords: [],
                        focusSecondsDelta: 0,
                        confidence: 0.65,
                        updateKind: .episodeStart
                    )
                }
                if returning {
                    await attentionLedger.recordTaskResumed(taskID: newTask.id, at: now)
                }
                if updated.justInterrupted, let oldTask = prevTask {
                    let oldKey = AttentionLedger.taskKey(title: oldTask.displayTitle, app: oldTask.sourceApp)
                    await attentionLedger.recordTaskInterrupted(
                        taskID: oldTask.id,
                        taskKey: oldKey,
                        displayLabel: oldTask.displayTitle,
                        appName: oldTask.sourceApp,
                        bySourceKey: interruptedSourceKey,
                        sourceLabel: interruptedLabel,
                        kind: interruptedKind,
                        focusedSecondsBefore: focusedBeforeSwitch,
                        at: now
                    )
                    let shouldProtect = await attentionLedger.shouldProtectAnchor(
                        taskTitle: oldTask.displayTitle,
                        taskApp: oldTask.sourceApp,
                        interruptionSourceKey: interruptedSourceKey
                    )
                    if shouldProtect {
                        await engine.setAnchorProtected(true, taskID: oldTask.id)
                    }
                }
                let evicted = await engine.drainEvictedInterruptedTasks()
                for item in evicted {
                    await attentionLedger.recordTaskAbandoned(
                        taskID: item.id,
                        fallbackTitle: item.title,
                        fallbackApp: item.sourceApp
                    )
                }
                let lens = await attentionLedger.todaySummary()
                guard let self else { return }
                self.fourLensSummary = lens
                self.refreshMemoryAndTelemetryUI()
            }
        } else if structuralChanged {
            Task { [weak self, engine, attentionLedger] in
                let evicted = await engine.drainEvictedInterruptedTasks()
                guard !evicted.isEmpty else { return }
                for item in evicted {
                    await attentionLedger.recordTaskAbandoned(
                        taskID: item.id,
                        fallbackTitle: item.title,
                        fallbackApp: item.sourceApp
                    )
                }
                let lens = await attentionLedger.todaySummary()
                guard let self else { return }
                self.fourLensSummary = lens
            }
        }

        snapshot = updated
        if let signal {
            lastSignal = signal
        }
        if let enrichment {
            lastEnrichment = enrichment
        }
        lastLocalRuleMatched = localRuleMatched
        trackPastTimestamp(updated, now: now)

        let justSwitched = currentChanged && oldSnapshot.current != nil && updated.current != nil
        if let metrics {
            presence.reportFocusState(
                taskID: metrics.taskID,
                continuousSeconds: metrics.continuousSeconds,
                rapidSwitchCount2Min: metrics.rapidSwitchCount2Min,
                justSwitched: justSwitched,
                at: now
            )
        }

        let unlimitedDeepTrigger = (trafficMode == .unlimited && signal != nil && updated.current != nil)
        if (currentChanged || structuralChanged || unlimitedDeepTrigger) && updated.current != nil {
            submitToSemanticWorker(
                snapshot: updated,
                signal: signal ?? lastSignal,
                enrichment: enrichment ?? lastEnrichment,
                localRuleMatched: localRuleMatched
            )
        }

        if currentChanged && updated.current != nil {
            catYielded = false
            let wasAlreadyShowingTask = oldSnapshot.current != nil
            let returning = updated.current?.isResumed == true
            let returnedFromInterruption = oldSnapshot.lastInterruptionKind.protectsPriorMainline && returning
            let delayMS = InterruptionAndFeishuAnalyzer.AttentionCadence.revealDelayMilliseconds(
                interruption: enrichment?.interruptionKind ?? updated.lastInterruptionKind,
                isResumed: returning,
                returnedFromInterruption: returnedFromInterruption
            )
            activeResonanceAside = InterruptionAndFeishuAnalyzer.AttentionCadence.orbitAside(
                awayReturnSeconds: nil,
                interruptedBy: updated.lastInterruptionKind,
                isResumed: returning,
                revision: updated.revision
            )

            if phase == .open {
                // 星轨已展开：直接更新圈内三线，小灰猫轻跳庆祝变轨，重置收拢倒计时
                renderOrbit(animated: false)
                if wasAlreadyShowingTask && !catYielded {
                    companion?.hopHUD(returning: returning)
                }
                scheduleAutoFold()
            } else if updated.primaryReturn != nil || !wasAlreadyShowingTask {
                // 情绪渐进缓冲：回归原主线 650ms 快速接回，即时消息 2200ms 防打扰，普通切窗 1050ms 舒缓沉淀
                scheduleGradualReveal(
                    forTaskID: updated.current?.id,
                    hopOnArrive: wasAlreadyShowingTask,
                    returning: returning,
                    delayMilliseconds: delayMS
                )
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

    private func scheduleGradualReveal(
        forTaskID expectedID: Int?,
        hopOnArrive: Bool,
        returning: Bool,
        delayMilliseconds: Int = 1050
    ) {
        revealDelayTask?.cancel()
        revealDelayTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(max(200, delayMilliseconds)))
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

    /// 按离开过去主线的时长与打断原因情绪渐进生成「天然两行」对话框文案：
    /// 第 1 行极短情绪引子，第 2 行优先使用模型提炼短标题，兜底语义精简至 ≤ 7.5 视觉字宽，绝不折词！
    static func pastBubbleMessage(
        for task: ContextTask,
        waitingSeconds: Double,
        interruptedBy: InterruptionKind = .none
    ) -> String {
        let short = HUDLayout.compactTitle(task.displayTitle, maxUnits: 7.5)
        return InterruptionAndFeishuAnalyzer.AttentionCadence.foldedPastBubble(
            shortTitle: short,
            waitingSeconds: waitingSeconds,
            interruptedBy: interruptedBy
        )
    }

    private func syncFoldedPastBubble(now: Double) {
        guard started, !idleHidden, phase == .folded, pastBubbleReminder,
              let past = snapshot.primaryReturn else {
            withdrawPastBubble()
            return
        }
        let waited = pastWaitingSince > 0 ? max(0, now - pastWaitingSince) : 0
        let text = Self.pastBubbleMessage(
            for: past,
            waitingSeconds: waited,
            interruptedBy: snapshot.lastInterruptionKind
        )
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
        let aside = demo ? nil : activeResonanceAside
        let orbitView = HUDOrbitView(
            snapshot: snapshot,
            left: left,
            demo: demo,
            animateStars: animateStars,
            resonanceAside: aside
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
        hasher.combine(aside)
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

                Text("仅发送窗口标题、深层界面线索、脱敏文件名与已记住的忙碌主线，绝不截图或上传密码框、无痕窗口与正文输入；密钥仅存 macOS 钥匙串。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            PresenceResonanceSection(presence: thread.presence)

            Section("今日注意力四问") {
                LabeledContent {
                    Text(thread.fourLensSummary.durationLine)
                        .foregroundStyle(thread.fourLensSummary.hasData ? Color.primary : Color.secondary)
                        .multilineTextAlignment(.trailing)
                } label: {
                    Label("时间大头", systemImage: "clock")
                }
                LabeledContent {
                    Text(thread.fourLensSummary.interruptionLine)
                        .foregroundStyle(thread.fourLensSummary.hasData ? Color.primary : Color.secondary)
                        .multilineTextAlignment(.trailing)
                } label: {
                    Label("最频打断", systemImage: "bolt")
                }
                LabeledContent {
                    Text(thread.fourLensSummary.recoveryCostLine)
                        .foregroundStyle(thread.fourLensSummary.hasData ? Color.primary : Color.secondary)
                        .multilineTextAlignment(.trailing)
                } label: {
                    Label("最难接回", systemImage: "arrow.uturn.backward")
                }
                LabeledContent {
                    Text(thread.fourLensSummary.forgottenRiskLine)
                        .foregroundStyle(thread.fourLensSummary.hasData ? Color.primary : Color.secondary)
                        .multilineTextAlignment(.trailing)
                } label: {
                    Label("最易沉海", systemImage: "archivebox")
                }

                HStack(spacing: 10) {
                    Text("时间占比与事件频次独立分账，不互相污染，全部数据留在本机。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("清空今日观测") {
                        thread.clearAttentionLedger()
                    }
                    .disabled(!thread.fourLensSummary.hasData)
                }
            }

            Section("墨咕记忆与省流规则") {
                Text("已记住 \(thread.memorySnapshot.mainlines.count) 条忙碌主线 · 已沉淀 \(thread.memorySnapshot.appRules.count) 条分应用省流规则 · 本地命中 \(thread.memorySnapshot.localRuleHits) 次（约省 \(thread.memorySnapshot.estimatedTokensSaved) tokens）")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                if !thread.memorySnapshot.mainlines.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("最近忙碌主线")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(thread.memorySnapshot.mainlines.prefix(5)) { item in
                            HStack(alignment: .top, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(item.shortTitle)
                                            .font(.callout.weight(.medium))
                                        if !item.apps.isEmpty {
                                            Text(item.apps.prefix(3).joined(separator: " · "))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    if !item.summary.isEmpty {
                                        Text(item.summary)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 8)
                                Button("遗忘") {
                                    thread.deleteMainlineMemory(id: item.id)
                                }
                                .buttonStyle(.borderless)
                                .font(.caption)
                            }
                        }
                    }
                }

                if !thread.memorySnapshot.appRules.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("已学分应用识别规则（本机零 token 清洗）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(thread.memorySnapshot.appRules.prefix(6)) { rule in
                            HStack(alignment: .center, spacing: 8) {
                                Toggle(isOn: Binding(
                                    get: { rule.enabled },
                                    set: { thread.toggleAppRuleEnabled($0, id: rule.id) }
                                )) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(rule.appName)（\(rule.preferredSource.rawValue) · 学习 \(rule.learnedCount) 次）")
                                            .font(.callout)
                                        if !rule.rationale.isEmpty {
                                            Text(rule.rationale)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                Spacer(minLength: 8)
                                Button("删除") {
                                    thread.deleteAppRule(id: rule.id)
                                }
                                .buttonStyle(.borderless)
                                .font(.caption)
                            }
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button("清空记忆与规则") {
                        thread.clearAllMemoryAndRules()
                    }
                    .disabled(thread.memorySnapshot.mainlines.isEmpty && thread.memorySnapshot.appRules.isEmpty)
                }

                Text("开启「不限量 · 深度记忆」后，墨咕会以更高频次理解你的窗口焦点，把飞书群聊/文档、IDE、浏览器等常用应用的噪音规律提炼为本地规则，切回低流量或离线后也能省 token 精准识别。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("用户体验计划（默认严格关闭）") {
                Picker("参与级别", selection: $thread.telemetryLevel) {
                    ForEach(ExperienceTelemetryLevel.allCases) { level in
                        Text(level.label).tag(level)
                    }
                }

                Text(thread.telemetryLevel.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Text(thread.telemetrySummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Button("预览脱敏数据") { thread.openTelemetryPreview() }
                    Button("导出脱敏包…") { thread.exportTelemetryPackage() }
                    Button("清空记录") { thread.clearTelemetryRecords() }
                }

                if !thread.telemetryExportStatus.isEmpty {
                    Text(thread.telemetryExportStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text("所有记录均先经本地强脱敏器抹除邮箱、URL、路径、单号与私人文件名，绝不后台静默上传；导出前可逐字预览，随时一键清空。")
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
        .background(
            Color.clear
                .sheet(isPresented: $thread.showTelemetryPreview) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("用户体验计划 · 脱敏数据预览")
                                .font(.headline)
                            Spacer()
                            Button("关闭") { thread.showTelemetryPreview = false }
                                .keyboardShortcut(.cancelAction)
                        }
                        Text("以下为将导出的本地 JSON 原文：所有邮箱、URL、本地路径、单号与私人文件名均已脱敏。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        ScrollView {
                            Text(verbatim: thread.telemetryPreviewText)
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
                    .frame(width: 560, height: 440)
                }
        )
    }
}

private struct PresenceResonanceSection: View {
    @ObservedObject var presence: CompanionPresenceHub

    var body: some View {
        Section("眼睛 × 脑子共鸣") {
            Text(presence.resonanceSummary)
                .font(.callout.weight(.medium))

            Toggle("离座 2 分钟后回座自动展开星轨递线头", isOn: $presence.returnToDeskEnabled)
            Toggle("深度专注（30 分钟+）顺延下颌自检至切窗缝隙", isOn: $presence.flowDeferralEnabled)
            Toggle("深夜或坐姿疲态叠加高频切窗时轻声提醒", isOn: $presence.fatigueResonanceEnabled)

            Text("同时开启「同学请注意坐姿！」与「刚才干嘛来着？」后自动联动：严重歪头告警永远优先不被压制，仅错峰温和自检；一切状态均留在本机内存。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
