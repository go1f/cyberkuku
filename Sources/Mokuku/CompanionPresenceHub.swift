import Foundation
import Combine

/// 跨插件共鸣事件：连接「眼睛（坐姿）」与「脑子（刚才干嘛来着？/ Thread）」。
enum PresenceEvent: Equatable, Sendable {
    /// 离座达到阈值并稳定回座，适合在回来瞬间轻声递上之前的线头。
    case returnedToDesk(awaySeconds: Double)
    /// 疲态脑雾共振：在座高频切窗，且叠加深夜或近期多次坐姿应变。
    case fatigueBrainFog(lateNight: Bool, recentStrains: Int, rapidSwitches: Int)
    /// 深度心流后刚好出现自然切窗喘气缝隙，适合顺口轻提放松下颌/双肩。
    case flowBreakOpportunity(focusedMinutes: Int)
}

/// 跨插件共鸣中枢：在宿主持有并注入各插件，纯本机状态机，无网络、无落盘敏感信息。
@MainActor
final class CompanionPresenceHub: ObservableObject {
    typealias PresenceEvent = Mokuku.PresenceEvent

    static let returnToDeskKey = "presence.returnToDesk"
    static let flowDeferralKey = "presence.flowDeferral"
    static let fatigueResonanceKey = "presence.fatigueResonance"

    private let defaults: UserDefaults
    private let awayDebounceSeconds: Double
    private let minAwaySecondsForRecall: Double
    private let returnSettleSeconds: Double
    private let returnCooldownSeconds: Double
    private let strainRisingDebounceSeconds: Double
    private let strainWindowSeconds: Double
    private let deepFlowSeconds: Double
    private let flowBreakMinimumSeconds: Double
    private let flowBreakCooldownSeconds: Double
    private let fatigueCooldownSeconds: Double

    // MARK: - 持久化共鸣开关（默认全开）

    @Published var returnToDeskEnabled: Bool {
        didSet {
            guard oldValue != returnToDeskEnabled else { return }
            defaults.set(returnToDeskEnabled, forKey: Self.returnToDeskKey)
            refreshResonanceSummary()
        }
    }

    @Published var flowDeferralEnabled: Bool {
        didSet {
            guard oldValue != flowDeferralEnabled else { return }
            defaults.set(flowDeferralEnabled, forKey: Self.flowDeferralKey)
            refreshResonanceSummary()
        }
    }

    @Published var fatigueResonanceEnabled: Bool {
        didSet {
            guard oldValue != fatigueResonanceEnabled else { return }
            defaults.set(fatigueResonanceEnabled, forKey: Self.fatigueResonanceKey)
            refreshResonanceSummary()
        }
    }

    // MARK: - 实时共鸣状态（供设置页与插件只读）

    @Published private(set) var eyesConnected: Bool = false
    @Published private(set) var brainConnected: Bool = false
    @Published private(set) var isSeated: Bool = true
    @Published private(set) var inDeepFlow: Bool = false
    @Published private(set) var recentStrainCount: Int = 0
    @Published private(set) var resonanceSummary: String = ""

    // MARK: - 内部状态机字段

    private var eventHandlers: [String: @MainActor (PresenceEvent) -> Void] = [:]

    private var missingFaceSince: Double?
    private var awayStartAt: Double?
    private var returnDetectedSince: Double?
    private var lastReturnEventAt: Double?

    private var lastPostureStrained: Bool = false
    private var lastStrainRecordedAt: Double?
    private var strainTimestamps: [Double] = []

    private var previousContinuousSeconds: Double = 0
    private var lastFlowBreakAt: Double?
    private var lastFatigueEventAt: Double?

    init(
        defaults: UserDefaults = .standard,
        awayDebounceSeconds: Double = 15.0,
        minAwaySecondsForRecall: Double = 120.0,
        returnSettleSeconds: Double = 1.5,
        returnCooldownSeconds: Double = 60.0,
        strainRisingDebounceSeconds: Double = 20.0,
        strainWindowSeconds: Double = 600.0,
        deepFlowSeconds: Double = 1800.0,
        flowBreakMinimumSeconds: Double = 1500.0,
        fatigueCooldownSeconds: Double = 2700.0
    ) {
        self.defaults = defaults
        self.awayDebounceSeconds = max(0, awayDebounceSeconds)
        self.minAwaySecondsForRecall = max(0, minAwaySecondsForRecall)
        self.returnSettleSeconds = max(0, returnSettleSeconds)
        self.returnCooldownSeconds = max(0, returnCooldownSeconds)
        self.strainRisingDebounceSeconds = max(0, strainRisingDebounceSeconds)
        self.strainWindowSeconds = max(1, strainWindowSeconds)
        self.deepFlowSeconds = max(0, deepFlowSeconds)
        self.flowBreakMinimumSeconds = max(0, flowBreakMinimumSeconds)
        self.flowBreakCooldownSeconds = min(300.0, max(0, flowBreakMinimumSeconds))
        self.fatigueCooldownSeconds = max(0, fatigueCooldownSeconds)

        self.returnToDeskEnabled = defaults.object(forKey: Self.returnToDeskKey) as? Bool ?? true
        self.flowDeferralEnabled = defaults.object(forKey: Self.flowDeferralKey) as? Bool ?? true
        self.fatigueResonanceEnabled = defaults.object(forKey: Self.fatigueResonanceKey) as? Bool ?? true
        self.resonanceSummary = Self.formatSummary(
            eyesConnected: false,
            brainConnected: false,
            isSeated: true,
            inDeepFlow: false
        )
    }

    // MARK: - 多观察者订阅

    func setEventHandler(id: String, handler: (@MainActor (PresenceEvent) -> Void)?) {
        if let handler {
            eventHandlers[id] = handler
        } else {
            eventHandlers.removeValue(forKey: id)
        }
    }

    private func broadcast(_ event: PresenceEvent) {
        let keys = eventHandlers.keys.sorted()
        for key in keys {
            eventHandlers[key]?(event)
        }
    }

    // MARK: - 眼睛侧（坐姿插件）上报

    func setEyesConnected(_ connected: Bool) {
        let changed = eyesConnected != connected
        eyesConnected = connected
        if !connected {
            missingFaceSince = nil
            awayStartAt = nil
            returnDetectedSince = nil
            lastPostureStrained = false
            if !isSeated {
                isSeated = true
            }
        }
        if changed || !connected {
            refreshResonanceSummary()
        }
    }

    func reportCameraPresence(faceDetected: Bool, postureStrained: Bool, at now: Double) {
        guard now.isFinite else { return }
        if !eyesConnected {
            eyesConnected = true
            refreshResonanceSummary()
        }

        pruneStrainTimestamps(at: now)
        if postureStrained && !lastPostureStrained {
            if let lastAt = lastStrainRecordedAt {
                if now - lastAt >= strainRisingDebounceSeconds || now < lastAt {
                    strainTimestamps.append(now)
                    lastStrainRecordedAt = now
                }
            } else {
                strainTimestamps.append(now)
                lastStrainRecordedAt = now
            }
        }
        lastPostureStrained = postureStrained
        syncRecentStrainCount()

        if isSeated {
            if faceDetected {
                missingFaceSince = nil
            } else {
                if let since = missingFaceSince {
                    if now < since {
                        missingFaceSince = now
                    } else if now - since >= awayDebounceSeconds {
                        isSeated = false
                        awayStartAt = since
                        returnDetectedSince = nil
                        refreshResonanceSummary()
                    }
                } else {
                    missingFaceSince = now
                    if awayDebounceSeconds == 0 {
                        isSeated = false
                        awayStartAt = now
                        returnDetectedSince = nil
                        refreshResonanceSummary()
                    }
                }
            }
        } else {
            if !faceDetected {
                returnDetectedSince = nil
            } else {
                if let since = returnDetectedSince {
                    if now < since {
                        returnDetectedSince = now
                    } else if now - since >= returnSettleSeconds {
                        completeReturnToDesk(returnedAt: since, settledAt: now)
                    }
                } else {
                    returnDetectedSince = now
                    if returnSettleSeconds == 0 {
                        completeReturnToDesk(returnedAt: now, settledAt: now)
                    }
                }
            }
        }
    }

    private func completeReturnToDesk(returnedAt: Double, settledAt now: Double) {
        let awaySeconds = max(0, returnedAt - (awayStartAt ?? returnedAt))
        isSeated = true
        missingFaceSince = nil
        awayStartAt = nil
        returnDetectedSince = nil
        refreshResonanceSummary()

        guard returnToDeskEnabled, awaySeconds >= minAwaySecondsForRecall else { return }
        if let lastAt = lastReturnEventAt, now >= lastAt, now - lastAt < returnCooldownSeconds {
            return
        }
        lastReturnEventAt = now
        broadcast(.returnedToDesk(awaySeconds: awaySeconds))
    }

    // MARK: - 脑子侧（Thread 插件）上报

    func setBrainConnected(_ connected: Bool) {
        let changed = brainConnected != connected
        brainConnected = connected
        if !connected {
            if inDeepFlow {
                inDeepFlow = false
            }
            previousContinuousSeconds = 0
        }
        if changed || !connected {
            refreshResonanceSummary()
        }
    }

    func reportFocusState(
        taskID: Int?,
        continuousSeconds: Double,
        rapidSwitchCount2Min: Int,
        justSwitched: Bool,
        hourOfDay: Int? = nil,
        at now: Double
    ) {
        guard now.isFinite else { return }
        if !brainConnected {
            brainConnected = true
            refreshResonanceSummary()
        }

        pruneStrainTimestamps(at: now)
        syncRecentStrainCount()

        let sanitizedContinuous = max(0, continuousSeconds.isFinite ? continuousSeconds : 0)
        let nextDeepFlow = (taskID != nil && sanitizedContinuous >= deepFlowSeconds)
        if inDeepFlow != nextDeepFlow {
            inDeepFlow = nextDeepFlow
            refreshResonanceSummary()
        }

        if justSwitched {
            let endedFocusSeconds = max(previousContinuousSeconds, sanitizedContinuous)
            if flowDeferralEnabled && endedFocusSeconds >= flowBreakMinimumSeconds {
                let cooledDown = lastFlowBreakAt.map { now < $0 || now - $0 >= flowBreakCooldownSeconds } ?? true
                if cooledDown {
                    lastFlowBreakAt = now
                    let focusedMinutes = max(1, Int(endedFocusSeconds / 60.0))
                    broadcast(.flowBreakOpportunity(focusedMinutes: focusedMinutes))
                }
            }
        }

        previousContinuousSeconds = taskID != nil ? sanitizedContinuous : 0

        let rawHour = hourOfDay ?? Calendar.current.component(.hour, from: Date())
        let normalizedHour = ((rawHour % 24) + 24) % 24
        let isLateNight = (normalizedHour >= 23 || normalizedHour < 5)
        if fatigueResonanceEnabled,
           isSeated,
           rapidSwitchCount2Min >= 6,
           (isLateNight || recentStrainCount >= 2) {
            let cooledDown = lastFatigueEventAt.map { now < $0 || now - $0 >= fatigueCooldownSeconds } ?? true
            if cooledDown {
                lastFatigueEventAt = now
                broadcast(.fatigueBrainFog(
                    lateNight: isLateNight,
                    recentStrains: recentStrainCount,
                    rapidSwitches: rapidSwitchCount2Min
                ))
            }
        }
    }

    // MARK: - 错峰提醒辅助判断

    /// 仅用于推迟「定时下颌放松自检」这类温和自检，严重歪头/高低肩视觉告警不受此影响。
    func shouldDeferGentleNudge(now: Double) -> Bool {
        _ = now
        return flowDeferralEnabled && brainConnected && inDeepFlow
    }

    // MARK: - 内部辅助

    private func pruneStrainTimestamps(at now: Double) {
        strainTimestamps.removeAll { now - $0 > strainWindowSeconds || $0 > now }
    }

    private func syncRecentStrainCount() {
        let count = strainTimestamps.count
        if recentStrainCount != count {
            recentStrainCount = count
        }
    }

    private func refreshResonanceSummary() {
        let next = Self.formatSummary(
            eyesConnected: eyesConnected,
            brainConnected: brainConnected,
            isSeated: isSeated,
            inDeepFlow: inDeepFlow
        )
        if resonanceSummary != next {
            resonanceSummary = next
        }
    }

    private static func formatSummary(
        eyesConnected: Bool,
        brainConnected: Bool,
        isSeated: Bool,
        inDeepFlow: Bool
    ) -> String {
        switch (eyesConnected, brainConnected) {
        case (true, true):
            if !isSeated { return "眼睛 × 脑子已联动 · 暂时离座" }
            if inDeepFlow { return "眼睛 × 脑子已联动 · 深度专注中" }
            return "眼睛 × 脑子已联动 · 在座专注"
        case (false, true):
            return "仅脑子在线（开启「同学请注意坐姿！」可解锁离座归来递线头）"
        case (true, false):
            return isSeated ? "仅眼睛在线" : "仅眼睛在线 · 暂时离座"
        case (false, false):
            return "等待插件接入（开启坐姿或「刚才干嘛来着？」后自动联动）"
        }
    }

    // MARK: - 确定性离线自检

    static func check() -> Bool {
        let suite = "mokuku.presence.check." + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { return false }
        defer { defaults.removePersistentDomain(forName: suite) }

        // 测试 1：5 秒短暂失脸不进入离座
        do {
            let hub = CompanionPresenceHub(defaults: defaults)
            var events: [PresenceEvent] = []
            hub.setEyesConnected(true)
            hub.setEventHandler(id: "t1") { events.append($0) }
            hub.reportCameraPresence(faceDetected: true, postureStrained: false, at: 0)
            hub.reportCameraPresence(faceDetected: false, postureStrained: false, at: 1)
            hub.reportCameraPresence(faceDetected: false, postureStrained: false, at: 6)
            guard hub.isSeated else { return false }
            hub.reportCameraPresence(faceDetected: true, postureStrained: false, at: 7)
            hub.reportCameraPresence(faceDetected: true, postureStrained: false, at: 10)
            guard hub.isSeated, events.isEmpty else { return false }
        }

        // 测试 2：连续 130 秒离座后稳定回座 2 秒，准确触发 1 次 .returnedToDesk（含多订阅与冷却校验）
        do {
            let hub = CompanionPresenceHub(defaults: defaults)
            var observerA: [PresenceEvent] = []
            var observerB: [PresenceEvent] = []
            hub.setEyesConnected(true)
            hub.setEventHandler(id: "a") { observerA.append($0) }
            hub.setEventHandler(id: "b") { observerB.append($0) }

            hub.reportCameraPresence(faceDetected: false, postureStrained: false, at: 0)
            hub.reportCameraPresence(faceDetected: false, postureStrained: false, at: 15)
            guard !hub.isSeated else { return false }
            hub.reportCameraPresence(faceDetected: false, postureStrained: false, at: 130)
            hub.reportCameraPresence(faceDetected: true, postureStrained: false, at: 130)
            guard !hub.isSeated, observerA.isEmpty else { return false }
            hub.reportCameraPresence(faceDetected: true, postureStrained: false, at: 132)
            guard hub.isSeated, observerA.count == 1, observerB.count == 1 else { return false }
            guard case .returnedToDesk(let awaySeconds) = observerA[0], awaySeconds >= 120.0 else { return false }
            // 回座后持续在座不重复触发
            hub.reportCameraPresence(faceDetected: true, postureStrained: false, at: 135)
            guard observerA.count == 1 else { return false }
        }

        // 测试 3：持续专注 35 分钟进入 inDeepFlow == true 并允许 shouldDeferGentleNudge，切窗瞬间触发 .flowBreakOpportunity
        do {
            let hub = CompanionPresenceHub(defaults: defaults)
            var events: [PresenceEvent] = []
            hub.setEyesConnected(true)
            hub.setBrainConnected(true)
            hub.setEventHandler(id: "t3") { events.append($0) }

            hub.reportFocusState(taskID: 1, continuousSeconds: 1200, rapidSwitchCount2Min: 0, justSwitched: false, hourOfDay: 14, at: 1200)
            guard !hub.inDeepFlow, !hub.shouldDeferGentleNudge(now: 1200) else { return false }

            hub.reportFocusState(taskID: 1, continuousSeconds: 2100, rapidSwitchCount2Min: 0, justSwitched: false, hourOfDay: 14, at: 2100)
            guard hub.inDeepFlow, hub.shouldDeferGentleNudge(now: 2100), events.isEmpty else { return false }

            hub.reportFocusState(taskID: 2, continuousSeconds: 0, rapidSwitchCount2Min: 1, justSwitched: true, hourOfDay: 14, at: 2105)
            guard !hub.inDeepFlow, !hub.shouldDeferGentleNudge(now: 2105) else { return false }
            guard events == [.flowBreakOpportunity(focusedMinutes: 35)] else { return false }
        }

        // 测试 4：2 分钟内 6 次快切 +（深夜 或 2 次坐姿应变）触发 1 次 .fatigueBrainFog，且 45 分钟冷却期内不再重复触发
        do {
            // 4a：深夜分支 + 45 分钟冷却
            let lateHub = CompanionPresenceHub(defaults: defaults)
            var lateEvents: [PresenceEvent] = []
            lateHub.setBrainConnected(true)
            lateHub.setEventHandler(id: "t4a") { lateEvents.append($0) }

            // 白天无坐姿应变不触发
            lateHub.reportFocusState(taskID: 1, continuousSeconds: 60, rapidSwitchCount2Min: 6, justSwitched: true, hourOfDay: 14, at: 100)
            guard lateEvents.isEmpty else { return false }

            // 深夜 + 6 次快切触发 1 次
            lateHub.reportFocusState(taskID: 2, continuousSeconds: 60, rapidSwitchCount2Min: 6, justSwitched: true, hourOfDay: 23, at: 200)
            guard lateEvents == [.fatigueBrainFog(lateNight: true, recentStrains: 0, rapidSwitches: 6)] else { return false }

            // 45 分钟（2700s）冷却期内不再重复触发
            lateHub.reportFocusState(taskID: 3, continuousSeconds: 60, rapidSwitchCount2Min: 8, justSwitched: true, hourOfDay: 23, at: 2000)
            guard lateEvents.count == 1 else { return false }

            // 冷却期过后可再次触发
            lateHub.reportFocusState(taskID: 4, continuousSeconds: 60, rapidSwitchCount2Min: 7, justSwitched: true, hourOfDay: 1, at: 2950)
            guard lateEvents.count == 2 else { return false }

            // 4b：白天 + 2 次坐姿应变上升沿（含 20s 间隔防抖）
            let strainHub = CompanionPresenceHub(defaults: defaults)
            var strainEvents: [PresenceEvent] = []
            strainHub.setEyesConnected(true)
            strainHub.setBrainConnected(true)
            strainHub.setEventHandler(id: "t4b") { strainEvents.append($0) }

            strainHub.reportCameraPresence(faceDetected: true, postureStrained: false, at: 99)
            strainHub.reportCameraPresence(faceDetected: true, postureStrained: true, at: 100) // 第 1 次应变
            strainHub.reportCameraPresence(faceDetected: true, postureStrained: false, at: 105)
            strainHub.reportCameraPresence(faceDetected: true, postureStrained: true, at: 110) // < 20s 忽略
            guard strainHub.recentStrainCount == 1 else { return false }
            strainHub.reportFocusState(taskID: 1, continuousSeconds: 30, rapidSwitchCount2Min: 6, justSwitched: true, hourOfDay: 15, at: 115)
            guard strainEvents.isEmpty else { return false }

            strainHub.reportCameraPresence(faceDetected: true, postureStrained: false, at: 120)
            strainHub.reportCameraPresence(faceDetected: true, postureStrained: true, at: 125) // 第 2 次应变（间隔 25s）
            guard strainHub.recentStrainCount == 2 else { return false }

            strainHub.reportFocusState(taskID: 2, continuousSeconds: 30, rapidSwitchCount2Min: 6, justSwitched: true, hourOfDay: 15, at: 130)
            guard strainEvents == [.fatigueBrainFog(lateNight: false, recentStrains: 2, rapidSwitches: 6)] else { return false }

            // 45 分钟冷却期内不再重复触发
            strainHub.reportFocusState(taskID: 3, continuousSeconds: 30, rapidSwitchCount2Min: 7, justSwitched: true, hourOfDay: 15, at: 1000)
            guard strainEvents.count == 1 else { return false }
        }

        // 测试 5：开关持久化与默认全开
        do {
            let hub = CompanionPresenceHub(defaults: defaults)
            guard hub.returnToDeskEnabled && hub.flowDeferralEnabled && hub.fatigueResonanceEnabled else { return false }
            hub.flowDeferralEnabled = false
            let reloaded = CompanionPresenceHub(defaults: defaults)
            guard reloaded.returnToDeskEnabled && !reloaded.flowDeferralEnabled && reloaded.fatigueResonanceEnabled else { return false }
        }

        return true
    }
}
