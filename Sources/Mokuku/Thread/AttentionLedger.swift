import Foundation

// MARK: - 四轨正交注意力观测数据结构（彻底解耦时间占比 × 事件频次 × 恢复成本 × 遗忘存活）

struct DurationBucket: Codable, Equatable, Sendable {
    let key: String
    var displayLabel: String
    var appName: String
    var sceneTag: String
    var totalSeconds: Double
    var episodeCount: Int
    var lastActiveAt: Date

    init(
        key: String,
        displayLabel: String,
        appName: String,
        sceneTag: String = "",
        totalSeconds: Double = 0,
        episodeCount: Int = 0,
        lastActiveAt: Date = Date()
    ) {
        self.key = key
        self.displayLabel = displayLabel
        self.appName = appName
        self.sceneTag = sceneTag
        self.totalSeconds = max(0, totalSeconds)
        self.episodeCount = max(0, episodeCount)
        self.lastActiveAt = lastActiveAt
    }
}

struct InterruptionBucket: Codable, Equatable, Sendable {
    let sourceKey: String
    var displayLabel: String
    var kind: InterruptionKind
    var eventCount: Int
    var lastOccurredAt: Date

    init(
        sourceKey: String,
        displayLabel: String,
        kind: InterruptionKind,
        eventCount: Int = 0,
        lastOccurredAt: Date = Date()
    ) {
        self.sourceKey = sourceKey
        self.displayLabel = displayLabel
        self.kind = kind
        self.eventCount = max(0, eventCount)
        self.lastOccurredAt = lastOccurredAt
    }
}

struct ResumptionBucket: Codable, Equatable, Sendable {
    let sourceKey: String
    var displayLabel: String
    var kind: InterruptionKind
    var lagsSeconds: [Double]
    var resumedCount: Int
    var unresumedCount: Int
    var totalDetourSwitches: Int

    init(
        sourceKey: String,
        displayLabel: String,
        kind: InterruptionKind,
        lagsSeconds: [Double] = [],
        resumedCount: Int = 0,
        unresumedCount: Int = 0,
        totalDetourSwitches: Int = 0
    ) {
        self.sourceKey = sourceKey
        self.displayLabel = displayLabel
        self.kind = kind
        self.lagsSeconds = lagsSeconds
        self.resumedCount = max(0, resumedCount)
        self.unresumedCount = max(0, unresumedCount)
        self.totalDetourSwitches = max(0, totalDetourSwitches)
    }

    var medianLagSeconds: Double? {
        guard !lagsSeconds.isEmpty else { return nil }
        let sorted = lagsSeconds.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) * 0.5
    }

    var totalClosed: Int { resumedCount + unresumedCount }

    var unresumedRate: Double {
        guard totalClosed > 0 else { return 0 }
        return Double(unresumedCount) / Double(totalClosed)
    }
}

struct TaskSurvivalBucket: Codable, Equatable, Sendable {
    let taskKey: String
    var displayLabel: String
    var appName: String
    var interruptedCount: Int
    var resumedCount: Int
    var completedCount: Int
    var abandonedCount: Int
    var lastSeenAt: Date

    init(
        taskKey: String,
        displayLabel: String,
        appName: String,
        interruptedCount: Int = 0,
        resumedCount: Int = 0,
        completedCount: Int = 0,
        abandonedCount: Int = 0,
        lastSeenAt: Date = Date()
    ) {
        self.taskKey = taskKey
        self.displayLabel = displayLabel
        self.appName = appName
        self.interruptedCount = max(0, interruptedCount)
        self.resumedCount = max(0, resumedCount)
        self.completedCount = max(0, completedCount)
        self.abandonedCount = max(0, abandonedCount)
        self.lastSeenAt = lastSeenAt
    }

    /// 显式标记完成不算“遗忘沉海”，分母只取 resumed + abandoned。
    var abandonmentRate: Double {
        let denom = resumedCount + abandonedCount
        guard denom > 0 else { return 0 }
        return Double(abandonedCount) / Double(denom)
    }
}

struct FourLensSummary: Equatable, Sendable {
    let hasData: Bool
    let durationLine: String
    let interruptionLine: String
    let recoveryCostLine: String
    let forgottenRiskLine: String
    let todayActiveMinutes: Int
    let todayInterruptionCount: Int

    static let empty = FourLensSummary(
        hasData: false,
        durationLine: "还在观察活跃时长分布…",
        interruptionLine: "暂无外部打断事件记录",
        recoveryCostLine: "待累积被打断后接回的真实样本",
        forgottenRiskLine: "暂无沉海未归任务",
        todayActiveMinutes: 0,
        todayInterruptionCount: 0
    )
}

/// 纯数值与通用类别脱敏汇总，绝不含任何窗口标题、人名、路径或应用内敏感内容。
struct RedactedAttentionSummary: Codable, Equatable, Sendable {
    let activeMinutes: Int
    let totalInterruptions: Int
    let topInterruptionKind: String
    let topInterruptionShare: Double
    let medianResumptionSecondsByKind: [String: Int]
    let overallAbandonmentRate: Double

    static let empty = RedactedAttentionSummary(
        activeMinutes: 0,
        totalInterruptions: 0,
        topInterruptionKind: "none",
        topInterruptionShare: 0,
        medianResumptionSecondsByKind: [:],
        overallAbandonmentRate: 0
    )
}

// MARK: - 纯本地四轨正交注意力观测账本（14 天滚动，0o600 原子落盘）

actor AttentionLedger {
    private static let maxDays = 14
    private static let maxBucketsPerDay = 60
    private static let maxLagSamples = 60
    private static let maxDurationDeltaSeconds = 120.0
    private static let interruptionDebounceSeconds = 15.0
    private static let minFocusBeforeInterruptSeconds = 15.0
    private static let abandonmentTimeoutSeconds = 2700.0 // 45 分钟

    private struct DayLedger: Codable, Equatable {
        var dayKey: String
        var durations: [String: DurationBucket] = [:]
        var interruptions: [String: InterruptionBucket] = [:]
        var resumptions: [String: ResumptionBucket] = [:]
        var survivals: [String: TaskSurvivalBucket] = [:]
    }

    private struct PersistedState: Codable {
        var schemaVersion: Int = 1
        var days: [String: DayLedger] = [:]
    }

    private struct PendingInterruption: Equatable {
        let taskID: Int
        let taskKey: String
        let displayLabel: String
        let appName: String
        let bySourceKey: String
        let sourceLabel: String
        let kind: InterruptionKind
        let interruptedAtMono: Double
        let interruptedDate: Date
        var detourSwitches: Int
    }

    private let storageURL: URL
    private var days: [String: DayLedger] = [:]
    private var lastInterruptionMonoBySource: [String: Double] = [:]
    private var pendingInterruptions: [Int: PendingInterruption] = [:]

    static func defaultStorageURL() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mokuku", isDirectory: true)
            .appendingPathComponent("attention-ledger.json", isDirectory: false)
    }

    init(storageURL: URL? = nil) {
        let resolvedURL = storageURL ?? Self.defaultStorageURL()
        self.storageURL = resolvedURL
        if let loaded = Self.loadState(from: resolvedURL) {
            self.days = loaded.days
        }
    }

    // MARK: - 轨 1：真实活跃时长（扣除空闲与离座）

    func recordActiveDuration(
        key: String,
        displayLabel: String,
        appName: String,
        sceneTag: String = "",
        secondsDelta: Double,
        isNewEpisode: Bool,
        date: Date = Date()
    ) {
        let cleanKey = Self.cleanKey(key)
        let cleanLabel = Self.cleanText(displayLabel, maxLength: 32)
        let cleanApp = Self.cleanText(appName, maxLength: 32)
        let cleanScene = Self.cleanText(sceneTag, maxLength: 24)
        guard !cleanKey.isEmpty, !cleanLabel.isEmpty, !ContextEventSource.isSensitiveText(cleanLabel) else {
            return
        }

        let clampedDelta = min(Self.maxDurationDeltaSeconds, max(0, secondsDelta))
        guard clampedDelta > 0 || isNewEpisode else { return }

        let dayKey = Self.dayKey(for: date)
        var ledger = days[dayKey] ?? DayLedger(dayKey: dayKey)
        var bucket = ledger.durations[cleanKey] ?? DurationBucket(
            key: cleanKey,
            displayLabel: cleanLabel,
            appName: cleanApp,
            sceneTag: cleanScene,
            lastActiveAt: date
        )
        bucket.displayLabel = cleanLabel
        if !cleanApp.isEmpty { bucket.appName = cleanApp }
        if !cleanScene.isEmpty { bucket.sceneTag = cleanScene }
        bucket.totalSeconds += clampedDelta
        if isNewEpisode { bucket.episodeCount += 1 }
        bucket.lastActiveAt = max(bucket.lastActiveAt, date)

        ledger.durations[cleanKey] = bucket
        pruneBuckets(&ledger)
        days[dayKey] = ledger
        pruneDays(referenceDate: date)
        persist()
    }

    // MARK: - 轨 2：外部打断上升沿事件计数（含被星轨忽略的系统通知/启动器/飞书空壳一瞥）

    func recordInterruptionEvent(
        sourceKey: String,
        displayLabel: String,
        kind: InterruptionKind,
        at monoNow: Double,
        date: Date = Date()
    ) {
        guard kind != .none else { return }
        let cleanKey = Self.cleanKey(sourceKey)
        let cleanLabel = Self.cleanText(displayLabel, maxLength: 28)
        guard !cleanKey.isEmpty, !cleanLabel.isEmpty, !ContextEventSource.isSensitiveText(cleanLabel) else {
            return
        }

        if let lastAt = lastInterruptionMonoBySource[cleanKey],
           monoNow >= lastAt,
           monoNow - lastAt < Self.interruptionDebounceSeconds {
            return
        }
        lastInterruptionMonoBySource[cleanKey] = monoNow

        let dayKey = Self.dayKey(for: date)
        var ledger = days[dayKey] ?? DayLedger(dayKey: dayKey)
        var bucket = ledger.interruptions[cleanKey] ?? InterruptionBucket(
            sourceKey: cleanKey,
            displayLabel: cleanLabel,
            kind: kind,
            lastOccurredAt: date
        )
        bucket.displayLabel = cleanLabel
        bucket.kind = kind
        bucket.eventCount += 1
        bucket.lastOccurredAt = max(bucket.lastOccurredAt, date)

        ledger.interruptions[cleanKey] = bucket
        pruneBuckets(&ledger)
        days[dayKey] = ledger
        pruneDays(referenceDate: date)
        persist()
    }

    // MARK: - 轨 3 & 轨 4：中断 → 恢复耗时（Resumption Lag）与未恢复存活状态机

    func recordTaskInterrupted(
        taskID: Int,
        taskKey: String,
        displayLabel: String,
        appName: String,
        bySourceKey: String,
        sourceLabel: String,
        kind: InterruptionKind,
        focusedSecondsBefore: Double,
        at monoNow: Double,
        date: Date = Date()
    ) {
        // 先为其它已经挂起的待回归任务累加“中途漂移窗数”
        for existingID in Array(pendingInterruptions.keys) where existingID != taskID {
            pendingInterruptions[existingID]?.detourSwitches += 1
        }

        guard focusedSecondsBefore >= Self.minFocusBeforeInterruptSeconds else { return }
        let cleanTaskKey = Self.cleanKey(taskKey)
        let cleanTaskLabel = Self.cleanText(displayLabel, maxLength: 32)
        let cleanApp = Self.cleanText(appName, maxLength: 32)
        let cleanSourceKey = Self.cleanKey(bySourceKey)
        let cleanSourceLabel = Self.cleanText(sourceLabel, maxLength: 28)
        guard !cleanTaskKey.isEmpty,
              !cleanTaskLabel.isEmpty,
              !cleanSourceKey.isEmpty,
              !ContextEventSource.isSensitiveText(cleanTaskLabel),
              !ContextEventSource.isSensitiveText(cleanSourceLabel) else {
            return
        }

        pendingInterruptions[taskID] = PendingInterruption(
            taskID: taskID,
            taskKey: cleanTaskKey,
            displayLabel: cleanTaskLabel,
            appName: cleanApp,
            bySourceKey: cleanSourceKey,
            sourceLabel: cleanSourceLabel,
            kind: kind,
            interruptedAtMono: monoNow,
            interruptedDate: date,
            detourSwitches: 0
        )

        let dayKey = Self.dayKey(for: date)
        var ledger = days[dayKey] ?? DayLedger(dayKey: dayKey)
        var survival = ledger.survivals[cleanTaskKey] ?? TaskSurvivalBucket(
            taskKey: cleanTaskKey,
            displayLabel: cleanTaskLabel,
            appName: cleanApp,
            lastSeenAt: date
        )
        survival.displayLabel = cleanTaskLabel
        if !cleanApp.isEmpty { survival.appName = cleanApp }
        survival.interruptedCount += 1
        survival.lastSeenAt = max(survival.lastSeenAt, date)

        ledger.survivals[cleanTaskKey] = survival
        pruneBuckets(&ledger)
        days[dayKey] = ledger
        pruneDays(referenceDate: date)
        persist()
    }

    func recordTaskResumed(taskID: Int, at monoNow: Double, date: Date = Date()) {
        guard let pending = pendingInterruptions.removeValue(forKey: taskID) else { return }
        let lag = monoNow - pending.interruptedAtMono
        guard lag >= 0 else { return }

        if lag > Self.abandonmentTimeoutSeconds {
            settleAbandoned(pending: pending, date: date)
            return
        }

        let dayKey = Self.dayKey(for: date)
        var ledger = days[dayKey] ?? DayLedger(dayKey: dayKey)

        var res = ledger.resumptions[pending.bySourceKey] ?? ResumptionBucket(
            sourceKey: pending.bySourceKey,
            displayLabel: pending.sourceLabel,
            kind: pending.kind
        )
        res.displayLabel = pending.sourceLabel
        res.kind = pending.kind
        res.resumedCount += 1
        res.totalDetourSwitches += pending.detourSwitches
        res.lagsSeconds.append(lag)
        if res.lagsSeconds.count > Self.maxLagSamples {
            res.lagsSeconds.removeFirst(res.lagsSeconds.count - Self.maxLagSamples)
        }
        ledger.resumptions[pending.bySourceKey] = res

        var survival = ledger.survivals[pending.taskKey] ?? TaskSurvivalBucket(
            taskKey: pending.taskKey,
            displayLabel: pending.displayLabel,
            appName: pending.appName,
            lastSeenAt: date
        )
        survival.displayLabel = pending.displayLabel
        survival.resumedCount += 1
        survival.lastSeenAt = max(survival.lastSeenAt, date)
        ledger.survivals[pending.taskKey] = survival

        pruneBuckets(&ledger)
        days[dayKey] = ledger
        pruneDays(referenceDate: date)
        persist()
    }

    func recordTaskCompleted(taskID: Int, date: Date = Date()) {
        guard let pending = pendingInterruptions.removeValue(forKey: taskID) else { return }
        let dayKey = Self.dayKey(for: date)
        var ledger = days[dayKey] ?? DayLedger(dayKey: dayKey)

        var survival = ledger.survivals[pending.taskKey] ?? TaskSurvivalBucket(
            taskKey: pending.taskKey,
            displayLabel: pending.displayLabel,
            appName: pending.appName,
            lastSeenAt: date
        )
        survival.displayLabel = pending.displayLabel
        survival.completedCount += 1
        survival.lastSeenAt = max(survival.lastSeenAt, date)
        ledger.survivals[pending.taskKey] = survival

        pruneBuckets(&ledger)
        days[dayKey] = ledger
        pruneDays(referenceDate: date)
        persist()
    }

    func recordTaskAbandoned(
        taskID: Int,
        fallbackTitle: String? = nil,
        fallbackApp: String? = nil,
        date: Date = Date()
    ) {
        if let pending = pendingInterruptions.removeValue(forKey: taskID) {
            settleAbandoned(pending: pending, date: date)
            return
        }
        guard let rawTitle = fallbackTitle, !rawTitle.isEmpty,
              !ContextEventSource.isSensitiveText(rawTitle) else { return }
        let app = Self.cleanText(fallbackApp ?? "", maxLength: 32)
        let label = Self.cleanText(rawTitle, maxLength: 32)
        let key = Self.taskKey(title: label, app: app)
        guard !key.isEmpty else { return }

        let dayKey = Self.dayKey(for: date)
        var ledger = days[dayKey] ?? DayLedger(dayKey: dayKey)
        var survival = ledger.survivals[key] ?? TaskSurvivalBucket(
            taskKey: key,
            displayLabel: label,
            appName: app,
            lastSeenAt: date
        )
        survival.abandonedCount += 1
        survival.lastSeenAt = max(survival.lastSeenAt, date)
        ledger.survivals[key] = survival
        pruneBuckets(&ledger)
        days[dayKey] = ledger
        pruneDays(referenceDate: date)
        persist()
    }

    func sweepExpiredPending(at monoNow: Double, date: Date = Date()) {
        let expiredIDs = pendingInterruptions.values
            .filter { monoNow >= $0.interruptedAtMono && (monoNow - $0.interruptedAtMono) > Self.abandonmentTimeoutSeconds }
            .map(\.taskID)
        guard !expiredIDs.isEmpty else { return }
        for id in expiredIDs {
            if let pending = pendingInterruptions.removeValue(forKey: id) {
                settleAbandoned(pending: pending, date: date)
            }
        }
    }

    func finalizeAllPendingAsAbandoned(date: Date = Date()) {
        let all = Array(pendingInterruptions.values)
        pendingInterruptions.removeAll()
        for pending in all {
            settleAbandoned(pending: pending, date: date)
        }
    }

    private func settleAbandoned(pending: PendingInterruption, date: Date) {
        let dayKey = Self.dayKey(for: date)
        var ledger = days[dayKey] ?? DayLedger(dayKey: dayKey)

        var res = ledger.resumptions[pending.bySourceKey] ?? ResumptionBucket(
            sourceKey: pending.bySourceKey,
            displayLabel: pending.sourceLabel,
            kind: pending.kind
        )
        res.displayLabel = pending.sourceLabel
        res.kind = pending.kind
        res.unresumedCount += 1
        res.totalDetourSwitches += pending.detourSwitches
        ledger.resumptions[pending.bySourceKey] = res

        var survival = ledger.survivals[pending.taskKey] ?? TaskSurvivalBucket(
            taskKey: pending.taskKey,
            displayLabel: pending.displayLabel,
            appName: pending.appName,
            lastSeenAt: date
        )
        survival.displayLabel = pending.displayLabel
        survival.abandonedCount += 1
        survival.lastSeenAt = max(survival.lastSeenAt, date)
        ledger.survivals[pending.taskKey] = survival

        pruneBuckets(&ledger)
        days[dayKey] = ledger
        pruneDays(referenceDate: date)
        persist()
    }

    // MARK: - 行为反哺：判断原主线是否需要“防沉海护航”

    func shouldProtectAnchor(taskTitle: String, taskApp: String, interruptionSourceKey: String) -> Bool {
        let tKey = Self.taskKey(title: taskTitle, app: taskApp)
        let sKey = Self.cleanKey(interruptionSourceKey)

        var taskAbandoned = 0
        var taskResumed = 0
        var sourceLags: [Double] = []
        var sourceUnresumed = 0
        var sourceResumed = 0

        for day in days.values {
            if let s = day.survivals[tKey] {
                taskAbandoned += s.abandonedCount
                taskResumed += s.resumedCount
            }
            if let r = day.resumptions[sKey] {
                sourceLags.append(contentsOf: r.lagsSeconds)
                sourceUnresumed += r.unresumedCount
                sourceResumed += r.resumedCount
            }
        }

        let taskDenom = taskAbandoned + taskResumed
        if taskAbandoned >= 2 && taskDenom > 0 && (Double(taskAbandoned) / Double(taskDenom)) >= 0.45 {
            return true
        }

        if let median = Self.median(of: sourceLags), median >= 420.0 {
            return true
        }

        let sourceDenom = sourceUnresumed + sourceResumed
        if sourceUnresumed >= 2 && sourceDenom > 0 && (Double(sourceUnresumed) / Double(sourceDenom)) >= 0.40 {
            return true
        }

        return false
    }

    // MARK: - 极简四问汇总 & 强脱敏纯数值导出

    func todaySummary(date: Date = Date()) -> FourLensSummary {
        let key = Self.dayKey(for: date)
        guard let ledger = days[key] else { return .empty }

        let totalSeconds = ledger.durations.values.reduce(0.0) { $0 + $1.totalSeconds }
        let totalInterruptions = ledger.interruptions.values.reduce(0) { $0 + $1.eventCount }
        let hasAny = totalSeconds > 0 || totalInterruptions > 0 || !ledger.resumptions.isEmpty || !ledger.survivals.isEmpty
        guard hasAny else { return .empty }

        // 问 1：时间花在哪里？（时间采样占比）
        let topDurations = ledger.durations.values
            .filter { $0.totalSeconds >= 10 }
            .sorted { $0.totalSeconds > $1.totalSeconds }
        let durationLine: String
        if !topDurations.isEmpty, totalSeconds > 0 {
            let parts = topDurations.prefix(2).map { item in
                let pct = Int(((item.totalSeconds / totalSeconds) * 100.0).rounded())
                return "\(item.displayLabel)（\(pct)%）"
            }
            durationLine = parts.joined(separator: " · ")
        } else {
            durationLine = "还在观察活跃时长分布…"
        }

        // 问 2：什么最频繁打断我？（事件上升沿次数占比）
        let topInterruptions = ledger.interruptions.values
            .filter { $0.eventCount > 0 }
            .sorted { $0.eventCount > $1.eventCount }
        let interruptionLine: String
        if let top = topInterruptions.first, totalInterruptions > 0 {
            let pct = Int(((Double(top.eventCount) / Double(totalInterruptions)) * 100.0).rounded())
            interruptionLine = "\(top.displayLabel)（\(top.eventCount) 次，占打断 \(pct)%）"
        } else {
            interruptionLine = "暂无外部打断事件记录"
        }

        // 问 3：什么让我最难恢复专注？（中位恢复耗时 × 未归率）
        let scoredRecovery = ledger.resumptions.values
            .filter { $0.totalClosed > 0 }
            .sorted { lhs, rhs in
                let lm = lhs.medianLagSeconds ?? (lhs.unresumedCount > 0 ? 2700 : 0)
                let rm = rhs.medianLagSeconds ?? (rhs.unresumedCount > 0 ? 2700 : 0)
                if abs(lm - rm) > 1 { return lm > rm }
                return lhs.unresumedRate > rhs.unresumedRate
            }
        let recoveryCostLine: String
        if let hardest = scoredRecovery.first {
            let unresPct = Int((hardest.unresumedRate * 100.0).rounded())
            if let med = hardest.medianLagSeconds {
                recoveryCostLine = "\(hardest.displayLabel)（中位恢复 \(Self.formatDuration(med)) · \(unresPct)% 未接回）"
            } else {
                recoveryCostLine = "\(hardest.displayLabel)（\(hardest.unresumedCount) 次打断暂未接回）"
            }
        } else {
            recoveryCostLine = "待累积被打断后接回的真实样本"
        }

        // 问 4：哪些任务最容易被遗忘？（剔除显式已完成后的沉海率）
        let riskyTasks = ledger.survivals.values
            .filter { $0.abandonedCount > 0 }
            .sorted { lhs, rhs in
                if lhs.abandonedCount != rhs.abandonedCount { return lhs.abandonedCount > rhs.abandonedCount }
                return lhs.abandonmentRate > rhs.abandonmentRate
            }
        let forgottenRiskLine: String
        if let risky = riskyTasks.first {
            let label = risky.appName.isEmpty ? risky.displayLabel : "\(risky.appName) · \(risky.displayLabel)"
            forgottenRiskLine = "\(label)（被打断 \(risky.interruptedCount) 次 · \(risky.abandonedCount) 次未归）"
        } else {
            forgottenRiskLine = "暂无沉海未归任务"
        }

        return FourLensSummary(
            hasData: true,
            durationLine: durationLine,
            interruptionLine: interruptionLine,
            recoveryCostLine: recoveryCostLine,
            forgottenRiskLine: forgottenRiskLine,
            todayActiveMinutes: Int((totalSeconds / 60.0).rounded()),
            todayInterruptionCount: totalInterruptions
        )
    }

    func redactedSummary(date: Date = Date()) -> RedactedAttentionSummary {
        let key = Self.dayKey(for: date)
        guard let ledger = days[key] else { return .empty }

        let totalSeconds = ledger.durations.values.reduce(0.0) { $0 + $1.totalSeconds }
        var countsByKind: [String: Int] = [:]
        var totalInterruptions = 0
        for bucket in ledger.interruptions.values {
            countsByKind[bucket.kind.rawValue, default: 0] += bucket.eventCount
            totalInterruptions += bucket.eventCount
        }
        let topKindEntry = countsByKind.max { $0.value < $1.value }
        let topKind = topKindEntry?.key ?? "none"
        let topShare = totalInterruptions > 0
            ? ((Double(topKindEntry?.value ?? 0) / Double(totalInterruptions)) * 1000).rounded() / 1000
            : 0

        var lagsByKind: [String: [Double]] = [:]
        for bucket in ledger.resumptions.values {
            lagsByKind[bucket.kind.rawValue, default: []].append(contentsOf: bucket.lagsSeconds)
        }
        var medianByKind: [String: Int] = [:]
        for (kind, lags) in lagsByKind {
            if let med = Self.median(of: lags) {
                medianByKind[kind] = Int(med.rounded())
            }
        }

        let totalAbandoned = ledger.survivals.values.reduce(0) { $0 + $1.abandonedCount }
        let totalResumed = ledger.survivals.values.reduce(0) { $0 + $1.resumedCount }
        let denom = totalAbandoned + totalResumed
        let abandonRate = denom > 0
            ? ((Double(totalAbandoned) / Double(denom)) * 1000).rounded() / 1000
            : 0

        return RedactedAttentionSummary(
            activeMinutes: Int((totalSeconds / 60.0).rounded()),
            totalInterruptions: totalInterruptions,
            topInterruptionKind: topKind,
            topInterruptionShare: topShare,
            medianResumptionSecondsByKind: medianByKind,
            overallAbandonmentRate: abandonRate
        )
    }

    func clearAll() {
        days.removeAll()
        lastInterruptionMonoBySource.removeAll()
        pendingInterruptions.removeAll()
        persist()
    }

    // MARK: - 辅助方法

    static func taskKey(title: String, app: String) -> String {
        let t = cleanKey(title)
        let a = cleanKey(app)
        if t.isEmpty { return a }
        if a.isEmpty { return t }
        return "\(a)|\(t)"
    }

    static func dayKey(for date: Date) -> String {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 2026, c.month ?? 1, c.day ?? 1)
    }

    private static func formatDuration(_ seconds: Double) -> String {
        let secs = max(1, Int(seconds.rounded()))
        if secs < 60 { return "\(secs) 秒" }
        let mins = Int((Double(secs) / 60.0).rounded())
        return "\(mins) 分钟"
    }

    private static func median(of values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[mid] }
        return (sorted[mid - 1] + sorted[mid]) * 0.5
    }

    private static func cleanKey(_ raw: String) -> String {
        cleanText(raw, maxLength: 64).lowercased()
    }

    private static func cleanText(_ raw: String, maxLength: Int) -> String {
        raw.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(maxLength)
            .description
    }

    private func pruneBuckets(_ ledger: inout DayLedger) {
        if ledger.durations.count > Self.maxBucketsPerDay {
            let keep = ledger.durations.values.sorted { $0.totalSeconds > $1.totalSeconds }.prefix(Self.maxBucketsPerDay)
            ledger.durations = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0) })
        }
        if ledger.interruptions.count > Self.maxBucketsPerDay {
            let keep = ledger.interruptions.values.sorted { $0.eventCount > $1.eventCount }.prefix(Self.maxBucketsPerDay)
            ledger.interruptions = Dictionary(uniqueKeysWithValues: keep.map { ($0.sourceKey, $0) })
        }
        if ledger.resumptions.count > Self.maxBucketsPerDay {
            let keep = ledger.resumptions.values.sorted { $0.totalClosed > $1.totalClosed }.prefix(Self.maxBucketsPerDay)
            ledger.resumptions = Dictionary(uniqueKeysWithValues: keep.map { ($0.sourceKey, $0) })
        }
        if ledger.survivals.count > Self.maxBucketsPerDay {
            let keep = ledger.survivals.values.sorted { $0.interruptedCount > $1.interruptedCount }.prefix(Self.maxBucketsPerDay)
            ledger.survivals = Dictionary(uniqueKeysWithValues: keep.map { ($0.taskKey, $0) })
        }
    }

    private func pruneDays(referenceDate: Date) {
        guard days.count > Self.maxDays else { return }
        let sortedKeys = days.keys.sorted(by: >)
        let keepSet = Set(sortedKeys.prefix(Self.maxDays))
        days = days.filter { keepSet.contains($0.key) }
        _ = referenceDate
    }

    private func persist() {
        let state = PersistedState(schemaVersion: 1, days: days)
        guard let data = try? SecureJSONStorage.encode(state) else { return }
        try? SecureJSONStorage.writeAtomically(data, to: storageURL)
    }

    private static func loadState(from url: URL) -> PersistedState? {
        guard let data = try? SecureJSONStorage.read(from: url) else { return nil }
        return try? SecureJSONStorage.decode(PersistedState.self, from: data)
    }
}

// MARK: - 离线确定性自检

extension AttentionLedger {
    static func check() async -> Bool {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("mokuku-attention-ledger-check-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }
        let url = tempDir.appendingPathComponent("attention-ledger.json")
        let day = Date(timeIntervalSince1970: 1_800_000_000)

        // 用例 1：复现用户提出的「长度偏差抽样悖论」
        // 查阅技术资料 20 × 3min = 60min (25% 时间)
        // 回复飞书消息 30 × 2min = 60min (25% 时间，却占外部打断事件 30/32 = 93.8%、全事件 30/52 = 57.7%!)
        // 参加会议     2 × 60min = 120min (50% 时间，仅占外部打断事件 2/32 = 6.3%)
        let ledger = AttentionLedger(storageURL: url)
        for i in 0..<20 {
            await ledger.recordActiveDuration(key: "docs", displayLabel: "查阅技术资料", appName: "Chrome", secondsDelta: 120, isNewEpisode: true, date: day)
            await ledger.recordActiveDuration(key: "docs", displayLabel: "查阅技术资料", appName: "Chrome", secondsDelta: 60, isNewEpisode: false, date: day)
            _ = i
        }
        for i in 0..<30 {
            await ledger.recordActiveDuration(key: "feishu-chat", displayLabel: "回复飞书消息", appName: "飞书", secondsDelta: 120, isNewEpisode: true, date: day)
            await ledger.recordInterruptionEvent(sourceKey: "feishu-chat", displayLabel: "回复飞书消息", kind: .quickChat, at: Double(i * 100), date: day)
        }
        for i in 0..<2 {
            // 每次 60 分钟拆成 30 × 120s 增量心跳结账（模拟真实 30s 滚存）
            await ledger.recordActiveDuration(key: "meeting", displayLabel: "参加会议", appName: "飞书会议", secondsDelta: 120, isNewEpisode: true, date: day)
            for _ in 0..<29 {
                await ledger.recordActiveDuration(key: "meeting", displayLabel: "参加会议", appName: "飞书会议", secondsDelta: 120, isNewEpisode: false, date: day)
            }
            await ledger.recordInterruptionEvent(sourceKey: "meeting", displayLabel: "参加会议", kind: .incomingCall, at: Double(10_000 + i * 4000), date: day)
        }

        let s1 = await ledger.todaySummary(date: day)
        guard s1.hasData,
              s1.todayActiveMinutes == 240,
              s1.todayInterruptionCount == 32,
              s1.durationLine.hasPrefix("参加会议（50%）"),
              s1.interruptionLine.hasPrefix("回复飞书消息（30 次，占打断 94%）") else {
            return false
        }

        // 用例 2：微打断计数与 15 秒上升沿防抖（且不污染轨 1 活跃时长）
        let url2 = tempDir.appendingPathComponent("ledger-2.json")
        let l2 = AttentionLedger(storageURL: url2)
        await l2.recordInterruptionEvent(sourceKey: "sys-notif", displayLabel: "系统通知", kind: .systemNotification, at: 10, date: day)
        await l2.recordInterruptionEvent(sourceKey: "sys-notif", displayLabel: "系统通知", kind: .systemNotification, at: 15, date: day) // 5s 内去重
        await l2.recordInterruptionEvent(sourceKey: "sys-notif", displayLabel: "系统通知", kind: .systemNotification, at: 30, date: day) // >=15s 计第 2 次
        let s2 = await l2.todaySummary(date: day)
        guard s2.todayActiveMinutes == 0,
              s2.todayInterruptionCount == 2,
              s2.interruptionLine.contains("系统通知（2 次") else {
            return false
        }

        // 用例 3：中位恢复成本与未归率 + 防沉海保护反哺
        let url3 = tempDir.appendingPathComponent("ledger-3.json")
        let l3 = AttentionLedger(storageURL: url3)
        // 快聊恢复 2 分钟
        await l3.recordTaskInterrupted(taskID: 1, taskKey: "xcode|main", displayLabel: "主线A", appName: "Xcode", bySourceKey: "chat", sourceLabel: "飞书·消息", kind: .quickChat, focusedSecondsBefore: 300, at: 100, date: day)
        await l3.recordTaskResumed(taskID: 1, at: 220, date: day)
        // 会议恢复 16 分钟 + 1 次沉海未归
        await l3.recordTaskInterrupted(taskID: 2, taskKey: "xcode|main", displayLabel: "主线A", appName: "Xcode", bySourceKey: "call", sourceLabel: "飞书·会议", kind: .incomingCall, focusedSecondsBefore: 600, at: 500, date: day)
        await l3.recordTaskResumed(taskID: 2, at: 1460, date: day)
        await l3.recordTaskInterrupted(taskID: 3, taskKey: "xcode|main", displayLabel: "主线A", appName: "Xcode", bySourceKey: "call", sourceLabel: "飞书·会议", kind: .incomingCall, focusedSecondsBefore: 600, at: 2000, date: day)
        await l3.recordTaskAbandoned(taskID: 3, date: day)

        let s3 = await l3.todaySummary(date: day)
        guard s3.recoveryCostLine.hasPrefix("飞书·会议（中位恢复 16 分钟 · 50% 未接回）") else {
            return false
        }
        guard await l3.shouldProtectAnchor(taskTitle: "主线X", taskApp: "App", interruptionSourceKey: "call") == true,
              await l3.shouldProtectAnchor(taskTitle: "主线X", taskApp: "App", interruptionSourceKey: "chat") == false else {
            return false
        }

        // 用例 4：遗忘存活与显式完成排除（完成绝不计入 abandoned）
        let url4 = tempDir.appendingPathComponent("ledger-4.json")
        let l4 = AttentionLedger(storageURL: url4)
        // 任务 A：被打断 3 次（2 次沉海，1 次回归）
        let keyA = AttentionLedger.taskKey(title: "上线公告", app: "飞书")
        for i in 0..<3 {
            await l4.recordTaskInterrupted(taskID: 10 + i, taskKey: keyA, displayLabel: "上线公告", appName: "飞书", bySourceKey: "chat", sourceLabel: "飞书·消息", kind: .quickChat, focusedSecondsBefore: 120, at: Double(i * 100), date: day)
        }
        await l4.recordTaskResumed(taskID: 10, at: 50, date: day)
        await l4.recordTaskAbandoned(taskID: 11, date: day)
        await l4.recordTaskAbandoned(taskID: 12, date: day)
        // 任务 B：被打断 2 次，用户都显式点已完成
        let keyB = AttentionLedger.taskKey(title: "周报", app: "飞书")
        for i in 0..<2 {
            await l4.recordTaskInterrupted(taskID: 20 + i, taskKey: keyB, displayLabel: "周报", appName: "飞书", bySourceKey: "chat", sourceLabel: "飞书·消息", kind: .quickChat, focusedSecondsBefore: 120, at: Double(500 + i * 100), date: day)
            await l4.recordTaskCompleted(taskID: 20 + i, date: day)
        }
        let s4 = await l4.todaySummary(date: day)
        guard s4.forgottenRiskLine == "飞书 · 上线公告（被打断 3 次 · 2 次未归）",
              await l4.shouldProtectAnchor(taskTitle: "上线公告", taskApp: "飞书", interruptionSourceKey: "none") == true,
              await l4.shouldProtectAnchor(taskTitle: "周报", taskApp: "飞书", interruptionSourceKey: "none") == false else {
            return false
        }

        // 用例 5：0o600 持久化重载、强脱敏不含任务标题、clearAll 清空
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let mode = attrs[.posixPermissions] as? NSNumber,
              (mode.intValue & 0o777) == 0o600 else {
            return false
        }
        let reloaded = AttentionLedger(storageURL: url)
        let sr = await reloaded.todaySummary(date: day)
        guard sr.todayActiveMinutes == 240, sr.todayInterruptionCount == 32 else { return false }

        let redacted = await l4.redactedSummary(date: day)
        guard let redactedData = try? SecureJSONStorage.encode(redacted),
              let redactedText = String(data: redactedData, encoding: .utf8),
              !redactedText.contains("上线公告"),
              !redactedText.contains("周报"),
              abs(redacted.overallAbandonmentRate - (2.0 / 3.0)) < 0.01 else {
            return false
        }

        await reloaded.clearAll()
        let cleared = await reloaded.todaySummary(date: day)
        guard !cleared.hasData else { return false }

        return true
    }
}
