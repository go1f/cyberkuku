import Foundation

struct TaskLocation: Equatable, Sendable {
    let app: String
    let label: String
    let edited: Bool

    init(app: String, label: String, edited: Bool = false) {
        self.app = app
        self.label = label
        self.edited = edited
    }
}

struct SemanticJudgment: Equatable, Sendable {
    enum Relation: String, Sendable {
        case sameAsTask
        case newTask
        case temporarySideLook
    }

    let targetTaskID: Int
    let baseRevision: Int
    let relation: Relation
    let mergeIntoTaskID: Int?
    let shortTitle: String?
    let futureHint: String?
    let reason: String
    let mainlineSummary: String?
    let mainlineKeywords: [String]
    let suggestedAppRule: AppRecognitionRule?

    init(
        targetTaskID: Int,
        baseRevision: Int,
        relation: Relation,
        mergeIntoTaskID: Int? = nil,
        shortTitle: String? = nil,
        futureHint: String? = nil,
        reason: String = "",
        mainlineSummary: String? = nil,
        mainlineKeywords: [String] = [],
        suggestedAppRule: AppRecognitionRule? = nil
    ) {
        self.targetTaskID = targetTaskID
        self.baseRevision = baseRevision
        self.relation = relation
        self.mergeIntoTaskID = mergeIntoTaskID
        self.shortTitle = shortTitle
        self.futureHint = futureHint
        self.reason = reason
        self.mainlineSummary = mainlineSummary
        self.mainlineKeywords = mainlineKeywords
        self.suggestedAppRule = suggestedAppRule
    }
}

enum UserCorrection: Equatable, Sendable {
    case sameAsPast
    case pastCompleted
    case currentIsDistraction
}

struct ContextTask: Identifiable, Equatable, Sendable {
    let id: Int
    let title: String
    let sourceApp: String
    let detail: String
    let isCandidate: Bool
    let isResumed: Bool
    let canReturn: Bool
    let failure: RestoreFailure?
    let canFallbackToApp: Bool
    let shortTitle: String?
    let locations: [TaskLocation]
    let semanticReason: String

    var displayTitle: String {
        if let s = shortTitle, !s.isEmpty { return s }
        return title
    }

    init(
        id: Int,
        title: String,
        sourceApp: String = "",
        detail: String = "",
        isCandidate: Bool = false,
        isResumed: Bool = false,
        canReturn: Bool = false,
        failure: RestoreFailure? = nil,
        canFallbackToApp: Bool = false,
        shortTitle: String? = nil,
        locations: [TaskLocation] = [],
        semanticReason: String = ""
    ) {
        self.id = id
        self.title = title
        self.sourceApp = sourceApp
        self.detail = detail
        self.isCandidate = isCandidate
        self.isResumed = isResumed
        self.canReturn = canReturn
        self.failure = failure
        self.canFallbackToApp = canFallbackToApp
        self.shortTitle = shortTitle
        self.locations = locations
        self.semanticReason = semanticReason
    }
}

struct ContextSnapshot: Equatable, Sendable {
    let revision: Int
    let current: ContextTask?
    let primaryReturn: ContextTask?
    let recent: [ContextTask]
    let candidate: ContextTask?
    let justInterrupted: Bool
    let isDemo: Bool
    let structuralRevision: Int
    let lastInterruptionKind: InterruptionKind
    let lastSceneTag: String

    init(
        revision: Int,
        current: ContextTask?,
        primaryReturn: ContextTask?,
        recent: [ContextTask],
        candidate: ContextTask?,
        justInterrupted: Bool,
        isDemo: Bool,
        structuralRevision: Int = 0,
        lastInterruptionKind: InterruptionKind = .none,
        lastSceneTag: String = ""
    ) {
        self.revision = revision
        self.current = current
        self.primaryReturn = primaryReturn
        self.recent = recent
        self.candidate = candidate
        self.justInterrupted = justInterrupted
        self.isDemo = isDemo
        self.structuralRevision = structuralRevision
        self.lastInterruptionKind = lastInterruptionKind
        self.lastSceneTag = lastSceneTag
    }

    static let empty = ContextSnapshot(
        revision: 0, current: nil, primaryReturn: nil, recent: [],
        candidate: nil, justInterrupted: false, isDemo: false
    )

    var hasReturnable: Bool { primaryReturn != nil || !recent.isEmpty }
    var allReturnable: [ContextTask] {
        (primaryReturn.map { [$0] } ?? []) + recent
    }
}

struct FocusMetrics: Equatable, Sendable {
    let taskID: Int?
    let continuousSeconds: Double
    let rapidSwitchCount2Min: Int
}

struct EvictedTaskInfo: Equatable, Sendable {
    let id: Int
    let title: String
    let sourceApp: String
    let wasInterrupted: Bool
}

/// 单一真相源上下文状态机：负责过滤自身窗口、稳定确认切换、跨应用同任务归并、
/// 维护被打断栈与恢复失败状态，并接受异步语义裁决与用户纠偏，保证 UI 与窗口回跳共享一致快照。
actor ContextEngine {
    private struct Entry {
        let id: Int
        let title: String
        let anchor: FocusItem
        var last: FocusItem
        var detail: String
        var isResumed: Bool
        var failure: RestoreFailure?
        var canFallbackToApp: Bool
        var shortTitle: String? = nil
        var locations: [TaskLocation] = []
        var semanticReason: String = ""
    }

    private static let maxHistory = 12
    private static let maxRecent = 4
    private static let maxLocations = 4
    private static let candidateDelay = 0.5
    private static let commitDelay = 2.0

    private let selfPID: pid_t
    private let selfBundleID: String?

    private var history: [Entry] = []
    private var interrupted: [Int] = []
    private var nextID: Int = 0
    private var revision: Int = 0
    private var structuralRevision: Int = 0
    private var userCorrectedTaskIDs: Set<Int> = []
    private var userMergedPairs: [(FocusItem, FocusItem)] = []
    private var pending: FocusItem?
    private var pendingSince: Double = 0
    private var candidateTask: ContextTask?
    private var started: Double = 0
    private var switchTimestamps: [Double] = []
    private var lastInterruptionKind: InterruptionKind = .none
    private var lastSceneTag: String = ""
    private var evictedInterruptedTasks: [EvictedTaskInfo] = []
    private var protectedAnchorTaskIDs: Set<Int> = []

    init(
        selfPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        selfBundleID: String? = Bundle.main.bundleIdentifier
    ) {
        self.selfPID = selfPID
        self.selfBundleID = selfBundleID
    }

    func observe(_ item: FocusItem?, pid: pid_t?, bundleID: String?, at time: Double) -> ContextSnapshot {
        observeCore(item, pid: pid, bundleID: bundleID, at: time, location: nil, interruptionKind: .none, sceneTag: "")
    }

    func observeSignal(_ signal: ContextSignal, localRule: AppliedRuleResult? = nil) -> ContextSnapshot {
        let pid: pid_t? = signal.pid > 0 ? signal.pid : nil
        if isSelfProcess(pid: pid, bundleID: signal.bundleID) {
            return snapshot(justInterrupted: false)
        }
        if signal.isSensitive {
            return observeCore(nil, pid: pid, bundleID: signal.bundleID, at: signal.timestamp, location: nil, interruptionKind: .none, sceneTag: "")
        }
        if signal.isTransientDialog {
            return snapshot(justInterrupted: false)
        }

        // 深度识别外部打断因素（系统通知 / 快捷启动器 / 通话 / 即时消息）与飞书真实子场景
        let enrichment = InterruptionAndFeishuAnalyzer.analyze(
            bundleID: signal.bundleID,
            appName: signal.appName,
            windowTitle: signal.windowTitle,
            section: signal.section,
            documentHint: signal.documentHint,
            webHostHint: signal.webHostHint,
            clues: signal.clues
        )

        if localRule?.shouldIgnore == true || enrichment.shouldIgnoreAsMicroSwitch {
            return snapshot(justInterrupted: false)
        }

        let trimmedApp = signal.appName.trimmingCharacters(in: .whitespacesAndNewlines)
        var rawCandidates: [String] = []
        if let rule = localRule, !rule.shouldIgnore {
            let cleaned = rule.cleanedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                rawCandidates.append(cleaned)
            }
        }
        let enrichedSubject = enrichment.cleanSubject.trimmingCharacters(in: .whitespacesAndNewlines)
        if !enrichedSubject.isEmpty {
            rawCandidates.append(enrichedSubject)
        }
        let docHint = signal.documentHint.trimmingCharacters(in: .whitespacesAndNewlines)
        if !docHint.isEmpty {
            rawCandidates.append(docHint)
        }
        let sec = signal.section.trimmingCharacters(in: .whitespacesAndNewlines)
        if !sec.isEmpty {
            rawCandidates.append(sec)
        }
        if enrichment.feishuScene == nil {
            for clue in signal.clues {
                let c = clue.trimmingCharacters(in: .whitespacesAndNewlines)
                if !c.isEmpty {
                    rawCandidates.append(c)
                    break
                }
            }
        }

        var seen: Set<String> = []
        let candidates = rawCandidates.filter { seen.insert($0).inserted }

        if trimmedApp.isEmpty && candidates.isEmpty {
            return observeCore(nil, pid: pid, bundleID: signal.bundleID, at: signal.timestamp, location: nil, interruptionKind: .none, sceneTag: "")
        }

        // 优先命中本地省流规则 / 飞书深度提纯主题，为空时依次回退 documentHint、section、clues。
        var chosenItem: FocusItem?
        var chosenLabel = ""
        for rawCandidate in candidates {
            let probe = FocusItem(trimmedApp, rawCandidate)
            if !probe.subject.isEmpty {
                chosenItem = probe
                chosenLabel = probe.subject
                break
            }
        }

        let item: FocusItem
        if let chosenItem {
            item = chosenItem
        } else {
            item = FocusItem(trimmedApp, candidates.first ?? "")
            chosenLabel = item.subject.isEmpty ? (candidates.first ?? trimmedApp) : item.subject
        }

        let location: TaskLocation?
        if !trimmedApp.isEmpty && !chosenLabel.isEmpty {
            location = TaskLocation(app: trimmedApp, label: chosenLabel, edited: signal.isEdited)
        } else {
            location = nil
        }

        return observeCore(
            item,
            pid: pid,
            bundleID: signal.bundleID,
            at: signal.timestamp,
            location: location,
            interruptionKind: enrichment.interruptionKind,
            sceneTag: enrichment.sceneTag
        )
    }

    func focusMetrics(at now: Double) -> FocusMetrics {
        pruneSwitchTimestamps(at: now)
        let continuous = history.isEmpty ? 0 : max(0, now - started)
        return FocusMetrics(
            taskID: history.first?.id,
            continuousSeconds: continuous,
            rapidSwitchCount2Min: switchTimestamps.count
        )
    }

    func drainEvictedInterruptedTasks() -> [EvictedTaskInfo] {
        guard !evictedInterruptedTasks.isEmpty else { return [] }
        let out = evictedInterruptedTasks
        evictedInterruptedTasks.removeAll()
        return out
    }

    func setAnchorProtected(_ protected: Bool, taskID: Int) {
        if protected {
            if history.contains(where: { $0.id == taskID }) {
                protectedAnchorTaskIDs.insert(taskID)
            }
        } else {
            protectedAnchorTaskIDs.remove(taskID)
        }
    }

    func applySemanticJudgment(_ judgment: SemanticJudgment) -> ContextSnapshot {
        // 陈旧防线：结构修订号已变或目标已不再是当前任务时静默忽略。
        guard judgment.baseRevision == structuralRevision,
              let currentEntry = history.first,
              currentEntry.id == judgment.targetTaskID else {
            return snapshot(justInterrupted: false)
        }

        let userProtected = userCorrectedTaskIDs.contains(judgment.targetTaskID)

        switch judgment.relation {
        case .sameAsTask:
            guard !userProtected,
                  let targetID = judgment.mergeIntoTaskID,
                  targetID != judgment.targetTaskID,
                  let targetIndex = history.firstIndex(where: { $0.id == targetID }),
                  targetIndex > 0 else {
                return snapshot(justInterrupted: false)
            }

            var target = history.remove(at: targetIndex)
            let current = history.removeFirst()

            target.locations = mergeLocations(newer: current.locations, older: target.locations)
            target.last = current.last
            target.failure = nil
            target.canFallbackToApp = false
            target.isResumed = false
            target.detail = backgroundDetail(for: target)
            if let validTitle = validShortTitle(judgment.shortTitle) {
                target.shortTitle = validTitle
            }
            if !judgment.reason.isEmpty {
                target.semanticReason = judgment.reason
            }

            interrupted.removeAll { $0 == target.id || $0 == current.id }
            history.insert(target, at: 0)
            if candidateTask?.id == current.id || candidateTask?.id == target.id {
                candidateTask = nil
            }
            pending = target.last

            revision += 1
            structuralRevision += 1
            return snapshot(justInterrupted: false)

        case .temporarySideLook:
            guard !userProtected,
                  let primaryEntry = resolvePrimaryReturnEntry(),
                  let primaryIndex = history.firstIndex(where: { $0.id == primaryEntry.id }),
                  primaryIndex > 0 else {
                return snapshot(justInterrupted: false)
            }

            var primary = history.remove(at: primaryIndex)
            var sideLook = history.removeFirst()

            sideLook.isResumed = false
            sideLook.detail = backgroundDetail(for: sideLook)
            if !judgment.reason.isEmpty {
                sideLook.semanticReason = judgment.reason
            }

            primary.failure = nil
            primary.canFallbackToApp = false
            primary.detail = backgroundDetail(for: primary)

            interrupted.removeAll { $0 == primary.id || $0 == sideLook.id }
            history.insert(primary, at: 0)
            history.append(sideLook)
            candidateTask = nil
            pending = nil

            revision += 1
            structuralRevision += 1
            return snapshot(justInterrupted: false)

        case .newTask:
            guard let validTitle = validShortTitle(judgment.shortTitle) else {
                return snapshot(justInterrupted: false)
            }
            history[0].shortTitle = validTitle
            history[0].semanticReason = judgment.reason
            // 纯短标题润色绝不重排任务顺序，也不自增 structuralRevision。
            revision += 1
            return snapshot(justInterrupted: false)
        }
    }

    func applyUserCorrection(_ correction: UserCorrection, at time: Double) -> ContextSnapshot {
        switch correction {
        case .sameAsPast:
            guard history.first != nil,
                  let pastEntry = resolvePrimaryReturnEntry(),
                  let pastIndex = history.firstIndex(where: { $0.id == pastEntry.id }),
                  pastIndex > 0 else {
                return snapshot(justInterrupted: false)
            }

            var past = history.remove(at: pastIndex)
            let current = history.removeFirst()

            rememberUserMergedPair(current.anchor, past.anchor)
            userCorrectedTaskIDs.insert(past.id)
            userCorrectedTaskIDs.insert(current.id)

            past.locations = mergeLocations(newer: current.locations, older: past.locations)
            past.last = current.last
            past.failure = nil
            past.canFallbackToApp = false
            past.isResumed = false
            past.detail = backgroundDetail(for: past)

            interrupted.removeAll { $0 == past.id || $0 == current.id }
            history.insert(past, at: 0)
            candidateTask = nil
            pending = past.last
            pendingSince = time
            started = time

            revision += 1
            structuralRevision += 1
            return snapshot(justInterrupted: false)

        case .pastCompleted:
            guard let pastEntry = resolvePrimaryReturnEntry() else {
                return snapshot(justInterrupted: false)
            }
            history.removeAll { $0.id == pastEntry.id }
            interrupted.removeAll { $0 == pastEntry.id }
            protectedAnchorTaskIDs.remove(pastEntry.id)
            if candidateTask?.id == pastEntry.id {
                candidateTask = nil
            }
            revision += 1
            structuralRevision += 1
            return snapshot(justInterrupted: false)

        case .currentIsDistraction:
            guard !history.isEmpty else {
                return snapshot(justInterrupted: false)
            }
            let pastEntry = resolvePrimaryReturnEntry()
            let removedCurrent = history.removeFirst()
            interrupted.removeAll { $0 == removedCurrent.id }
            protectedAnchorTaskIDs.remove(removedCurrent.id)
            userCorrectedTaskIDs.insert(removedCurrent.id)

            if let pastEntry,
               let pastIndex = history.firstIndex(where: { $0.id == pastEntry.id }) {
                var restored = history.remove(at: pastIndex)
                interrupted.removeAll { $0 == restored.id }
                protectedAnchorTaskIDs.remove(restored.id)
                restored.failure = nil
                restored.canFallbackToApp = false
                restored.detail = backgroundDetail(for: restored)
                history.insert(restored, at: 0)
            }

            candidateTask = nil
            pending = history.first?.last
            pendingSince = time
            started = history.isEmpty ? 0 : time

            revision += 1
            structuralRevision += 1
            return snapshot(justInterrupted: false)
        }
    }

    func markResumed(_ id: Int, at time: Double) -> ContextSnapshot {
        guard let index = history.firstIndex(where: { $0.id == id }) else {
            return snapshot(justInterrupted: false)
        }

        candidateTask = nil
        pending = history[index].last
        pendingSince = time
        protectedAnchorTaskIDs.remove(id)

        if index == 0 {
            history[0].isResumed = true
            history[0].failure = nil
            history[0].canFallbackToApp = false
            if let stackIndex = interrupted.firstIndex(of: id) {
                interrupted.removeSubrange(stackIndex...)
            }
            revision += 1
            return snapshot(justInterrupted: false)
        }

        let previousID = history[0].id
        history[0].isResumed = false
        history[0].detail = backgroundDetail(for: history[0])

        if let stackIndex = interrupted.firstIndex(of: id) {
            interrupted.removeSubrange(stackIndex...)
        } else {
            pushInterrupted(previousID)
        }

        var entry = history.remove(at: index)
        entry.isResumed = true
        entry.failure = nil
        entry.canFallbackToApp = false
        entry.detail = backgroundDetail(for: entry)
        history.insert(entry, at: 0)

        started = time
        revision += 1
        structuralRevision += 1
        return snapshot(justInterrupted: false)
    }

    func markRestoreFailed(_ id: Int, failure: RestoreFailure, canFallbackToApp: Bool) -> ContextSnapshot {
        guard let index = history.firstIndex(where: { $0.id == id }) else {
            return snapshot(justInterrupted: false)
        }
        history[index].failure = failure
        history[index].canFallbackToApp = canFallbackToApp
        revision += 1
        return snapshot(justInterrupted: false)
    }

    func clearFailure(_ id: Int) -> ContextSnapshot {
        guard let index = history.firstIndex(where: { $0.id == id }) else {
            return snapshot(justInterrupted: false)
        }
        if history[index].failure != nil || history[index].canFallbackToApp {
            history[index].failure = nil
            history[index].canFallbackToApp = false
            revision += 1
        }
        return snapshot(justInterrupted: false)
    }

    func discard(_ id: Int) -> ContextSnapshot {
        let hadHistory = history.contains { $0.id == id }
        let hadInterrupted = interrupted.contains(id)
        let hadCandidate = candidateTask?.id == id
        history.removeAll { $0.id == id }
        interrupted.removeAll { $0 == id }
        protectedAnchorTaskIDs.remove(id)
        if hadCandidate { candidateTask = nil }
        if hadHistory || hadInterrupted || hadCandidate {
            revision += 1
        }
        if hadHistory || hadInterrupted {
            structuralRevision += 1
        }
        return snapshot(justInterrupted: false)
    }

    func reset() -> ContextSnapshot {
        history.removeAll()
        interrupted.removeAll()
        userCorrectedTaskIDs.removeAll()
        userMergedPairs.removeAll()
        switchTimestamps.removeAll()
        lastInterruptionKind = .none
        lastSceneTag = ""
        evictedInterruptedTasks.removeAll()
        protectedAnchorTaskIDs.removeAll()
        pending = nil
        pendingSince = 0
        candidateTask = nil
        started = 0
        revision += 1
        structuralRevision += 1
        return snapshot(justInterrupted: false)
    }

    func currentSnapshot() -> ContextSnapshot {
        snapshot(justInterrupted: false)
    }

    func activeTaskID() -> Int? {
        history.first?.id
    }

    // MARK: - 内部状态流转

    private func observeCore(
        _ item: FocusItem?,
        pid: pid_t?,
        bundleID: String?,
        at time: Double,
        location: TaskLocation?,
        interruptionKind: InterruptionKind,
        sceneTag: String
    ) -> ContextSnapshot {
        if isSelfProcess(pid: pid, bundleID: bundleID) {
            return snapshot(justInterrupted: false)
        }

        if pending != item {
            pending = item
            pendingSince = time
            if candidateTask != nil {
                candidateTask = nil
                revision += 1
            }
        }

        guard let item else {
            return snapshot(justInterrupted: false)
        }

        if item == history.first?.last {
            if let location, !history.isEmpty, recordLocation(location, into: &history[0]) {
                revision += 1
            }
            return snapshot(justInterrupted: false)
        }

        // 不允许通过一连串弱相似标题链式归并，始终对照最后一次位置、锚点与用户同会话合并记忆。
        let matchedIndex = findMatchedIndex(for: item)

        if matchedIndex == 0 {
            guard time - pendingSince >= Self.candidateDelay else {
                return snapshot(justInterrupted: false)
            }
            history[0].last = item
            history[0].failure = nil
            history[0].canFallbackToApp = false
            history[0].detail = backgroundDetail(for: history[0])
            if let location {
                _ = recordLocation(location, into: &history[0])
            }
            lastInterruptionKind = interruptionKind
            lastSceneTag = sceneTag
            revision += 1
            return snapshot(justInterrupted: false)
        }

        if history.isEmpty {
            let title = resolvedTitle(for: item)
            var entry = Entry(
                id: nextID,
                title: title,
                anchor: item,
                last: item,
                detail: "",
                isResumed: false,
                failure: nil,
                canFallbackToApp: false
            )
            if let location {
                _ = recordLocation(location, into: &entry)
            }
            nextID += 1
            history.append(entry)
            started = time
            lastInterruptionKind = interruptionKind
            lastSceneTag = sceneTag
            revision += 1
            structuralRevision += 1
            return snapshot(justInterrupted: false)
        }

        let elapsed = time - pendingSince
        if elapsed < Self.commitDelay {
            if elapsed >= Self.candidateDelay {
                let candidateID = matchedIndex.map { history[$0].id } ?? nextID
                let candidateTitle = matchedIndex.map { history[$0].title } ?? resolvedTitle(for: item)
                let candidateShortTitle = matchedIndex.flatMap { history[$0].shortTitle }
                let nextCandidate = ContextTask(
                    id: candidateID,
                    title: candidateTitle,
                    sourceApp: item.source,
                    detail: "",
                    isCandidate: true,
                    isResumed: false,
                    canReturn: false,
                    failure: nil,
                    canFallbackToApp: false,
                    shortTitle: candidateShortTitle
                )
                if candidateTask != nextCandidate {
                    candidateTask = nextCandidate
                    revision += 1
                }
            }
            return snapshot(justInterrupted: false)
        }

        candidateTask = nil
        let previousID = history[0].id
        history[0].isResumed = false
        history[0].detail = backgroundDetail(for: history[0])

        let justInterrupted: Bool
        if let index = matchedIndex {
            var entry = history.remove(at: index)
            protectedAnchorTaskIDs.remove(entry.id)
            if let stackIndex = interrupted.firstIndex(of: entry.id) {
                interrupted.removeSubrange(stackIndex...)
                justInterrupted = false
            } else {
                pushInterrupted(previousID)
                justInterrupted = true
            }
            let previousLast = entry.last
            entry.last = item
            entry.isResumed = true
            entry.failure = nil
            entry.canFallbackToApp = false
            entry.detail = resumeDetail(title: entry.title, previousLast: previousLast, currentItem: item)
            if let location {
                _ = recordLocation(location, into: &entry)
            }
            history.insert(entry, at: 0)
        } else {
            pushInterrupted(previousID)
            let title = resolvedTitle(for: item)
            var entry = Entry(
                id: nextID,
                title: title,
                anchor: item,
                last: item,
                detail: "",
                isResumed: false,
                failure: nil,
                canFallbackToApp: false
            )
            if let location {
                _ = recordLocation(location, into: &entry)
            }
            nextID += 1
            history.insert(entry, at: 0)
            if history.count > Self.maxHistory {
                let evicted = history.removeLast()
                let wasInterrupted = interrupted.contains(evicted.id)
                if wasInterrupted {
                    evictedInterruptedTasks.append(EvictedTaskInfo(
                        id: evicted.id,
                        title: evicted.title,
                        sourceApp: evicted.last.source,
                        wasInterrupted: true
                    ))
                }
                interrupted.removeAll { $0 == evicted.id }
                protectedAnchorTaskIDs.remove(evicted.id)
            }
            justInterrupted = true
        }

        recordSwitchTimestamp(at: time)
        started = time
        lastInterruptionKind = interruptionKind
        lastSceneTag = sceneTag
        revision += 1
        structuralRevision += 1
        return snapshot(justInterrupted: justInterrupted)
    }

    private func recordSwitchTimestamp(at now: Double) {
        pruneSwitchTimestamps(at: now)
        switchTimestamps.append(now)
    }

    private func pruneSwitchTimestamps(at now: Double) {
        switchTimestamps.removeAll { now - $0 > 120.0 || $0 > now }
    }

    private func findMatchedIndex(for item: FocusItem) -> Int? {
        if let exact = history.firstIndex(where: { $0.last == item || $0.anchor == item }) {
            return exact
        }
        if let userMerged = history.firstIndex(where: { matchesUserMergedPairs(item, entry: $0) }) {
            return userMerged
        }
        return history.firstIndex(where: { $0.anchor.matches(item) })
    }

    private func rememberUserMergedPair(_ lhs: FocusItem, _ rhs: FocusItem) {
        let alreadyExists = userMergedPairs.contains { pair in
            (pair.0 == lhs && pair.1 == rhs) || (pair.0 == rhs && pair.1 == lhs)
        }
        if !alreadyExists {
            userMergedPairs.append((lhs, rhs))
        }
    }

    private func matchesUserMergedPairs(_ item: FocusItem, entry: Entry) -> Bool {
        for (a, b) in userMergedPairs {
            if itemMatchesReference(item, a) &&
                (itemMatchesReference(entry.anchor, b) || itemMatchesReference(entry.last, b)) {
                return true
            }
            if itemMatchesReference(item, b) &&
                (itemMatchesReference(entry.anchor, a) || itemMatchesReference(entry.last, a)) {
                return true
            }
        }
        return false
    }

    private func itemMatchesReference(_ lhs: FocusItem, _ rhs: FocusItem) -> Bool {
        lhs == rhs || lhs.matches(rhs)
    }

    private func recordLocation(_ location: TaskLocation, into entry: inout Entry) -> Bool {
        let before = entry.locations
        var updated = entry.locations
        updated.removeAll { $0.app == location.app && $0.label == location.label }
        updated.insert(location, at: 0)
        entry.locations = trimLocations(updated)
        return entry.locations != before
    }

    private func mergeLocations(newer: [TaskLocation], older: [TaskLocation]) -> [TaskLocation] {
        var combined: [TaskLocation] = []
        for loc in newer + older {
            if let existingIndex = combined.firstIndex(where: { $0.app == loc.app && $0.label == loc.label }) {
                if loc.edited && !combined[existingIndex].edited {
                    combined[existingIndex] = TaskLocation(app: loc.app, label: loc.label, edited: true)
                }
            } else {
                combined.append(loc)
            }
        }
        return trimLocations(combined)
    }

    private func trimLocations(_ locations: [TaskLocation]) -> [TaskLocation] {
        var result = locations
        while result.count > Self.maxLocations {
            if let uneditedIndex = result.lastIndex(where: { !$0.edited }) {
                result.remove(at: uneditedIndex)
            } else {
                result.removeLast()
            }
        }
        return result
    }

    private func validShortTitle(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
        guard (2...12).contains(trimmed.count) else { return nil }
        return trimmed
    }

    private func resolvePrimaryReturnEntry() -> Entry? {
        guard let currentID = history.first?.id else { return nil }
        let liveInterrupted = interrupted.filter { id in
            id != currentID && history.contains(where: { $0.id == id })
        }
        // 高风险锚点防沉海护航：若最近 3 个被打断位置内有受保护锚点，优先守住它，不被 1–2 个临时杂窗冲掉。
        if let protectedID = liveInterrupted.suffix(3).last(where: { protectedAnchorTaskIDs.contains($0) }),
           let protectedEntry = history.first(where: { $0.id == protectedID }) {
            return protectedEntry
        }
        if let topID = liveInterrupted.last,
           let found = history.first(where: { $0.id == topID }) {
            return found
        } else if history.count > 1 {
            return history[1]
        } else {
            return nil
        }
    }

    private func isSelfProcess(pid: pid_t?, bundleID: String?) -> Bool {
        if let pid, pid == selfPID {
            return true
        }
        if let bundleID, !bundleID.isEmpty,
           let selfBundleID, !selfBundleID.isEmpty,
           bundleID == selfBundleID {
            return true
        }
        return false
    }

    private func pushInterrupted(_ id: Int) {
        interrupted.removeAll { $0 == id }
        interrupted.append(id)
    }

    private func resolvedTitle(for item: FocusItem) -> String {
        item.subject.isEmpty ? item.source : item.subject
    }

    private func backgroundDetail(for entry: Entry) -> String {
        let subject = entry.last.subject
        guard !subject.isEmpty, subject != entry.title, subject != entry.last.source else {
            return ""
        }
        return subject
    }

    private func resumeDetail(title: String, previousLast: FocusItem, currentItem: FocusItem) -> String {
        guard previousLast != currentItem else { return "" }
        let previousSubject = previousLast.subject
        if !previousSubject.isEmpty && previousSubject != title && previousSubject != previousLast.source {
            return "上次停在 \(previousLast.source) · \(previousSubject)"
        }
        if !previousLast.source.isEmpty && !(title == previousLast.source && previousLast.source == currentItem.source) {
            return "上次停在 \(previousLast.source)"
        }
        return ""
    }

    private func makeTask(from entry: Entry, isCurrent: Bool) -> ContextTask {
        let sourceApp = entry.last.source
        let cleanDetail = sanitizedDetail(entry.detail, title: entry.title, sourceApp: sourceApp)
        return ContextTask(
            id: entry.id,
            title: entry.title,
            sourceApp: sourceApp,
            detail: cleanDetail,
            isCandidate: false,
            isResumed: isCurrent ? entry.isResumed : false,
            canReturn: !isCurrent,
            failure: entry.failure,
            canFallbackToApp: entry.canFallbackToApp,
            shortTitle: entry.shortTitle,
            locations: entry.locations,
            semanticReason: entry.semanticReason
        )
    }

    private func sanitizedDetail(_ raw: String, title: String, sourceApp: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed == title || trimmed == sourceApp { return "" }
        return trimmed
    }

    private func snapshot(justInterrupted: Bool) -> ContextSnapshot {
        guard let currentEntry = history.first else {
            return ContextSnapshot(
                revision: revision,
                current: nil,
                primaryReturn: nil,
                recent: [],
                candidate: candidateTask,
                justInterrupted: false,
                isDemo: false,
                structuralRevision: structuralRevision
            )
        }

        let currentID = currentEntry.id
        let primaryEntry = resolvePrimaryReturnEntry()
        let primaryID = primaryEntry?.id
        let recentEntries = history
            .filter { $0.id != currentID && $0.id != primaryID }
            .prefix(Self.maxRecent)

        return ContextSnapshot(
            revision: revision,
            current: makeTask(from: currentEntry, isCurrent: true),
            primaryReturn: primaryEntry.map { makeTask(from: $0, isCurrent: false) },
            recent: recentEntries.map { makeTask(from: $0, isCurrent: false) },
            candidate: candidateTask,
            justInterrupted: justInterrupted,
            isDemo: false,
            structuralRevision: structuralRevision,
            lastInterruptionKind: lastInterruptionKind,
            lastSceneTag: lastSceneTag
        )
    }

    static func check() async -> Bool {
        // 1. 自身 PID / BundleID 过滤零污染
        let ownPID: pid_t = 42424
        let ownBundle = "com.mokuku.test.self"
        let selfFilterEngine = ContextEngine(selfPID: ownPID, selfBundleID: ownBundle)
        let ignoredPID = await selfFilterEngine.observe(
            FocusItem("Mokuku", "设置"), pid: ownPID, bundleID: "com.other.app", at: 0
        )
        guard ignoredPID.current == nil, ignoredPID.revision == 0, !ignoredPID.justInterrupted else { return false }

        let ignoredBundle = await selfFilterEngine.observe(
            FocusItem("Mokuku", "面板"), pid: ownPID + 1, bundleID: ownBundle, at: 5
        )
        guard ignoredBundle.current == nil, ignoredBundle.revision == 0, !ignoredBundle.justInterrupted else { return false }

        let taskA = FocusItem("飞书", "确认付款期限")
        let enteredA = await selfFilterEngine.observe(taskA, pid: 1001, bundleID: "com.lark.desktop", at: 10)
        guard enteredA.current?.title == "确认付款期限", !enteredA.justInterrupted else { return false }

        _ = await selfFilterEngine.observe(FocusItem("Mokuku", "Thread"), pid: ownPID, bundleID: ownBundle, at: 11)
        let stillA = await selfFilterEngine.observe(FocusItem("Mokuku", "Thread"), pid: ownPID, bundleID: ownBundle, at: 15)
        guard stillA.current?.title == "确认付款期限",
              stillA.primaryReturn == nil,
              stillA.candidate == nil,
              !stillA.justInterrupted else { return false }

        // 2. App-Only 模式下 title == "Safari" 时 detail == ""（绝不重复显示两遍 Safari）
        let appOnlyEngine = ContextEngine(selfPID: ownPID, selfBundleID: ownBundle)
        let safariOnly = FocusItem("Safari", "")
        let s1 = await appOnlyEngine.observe(safariOnly, pid: 2001, bundleID: "com.apple.Safari", at: 0)
        guard s1.current?.title == "Safari",
              s1.current?.sourceApp == "Safari",
              s1.current?.detail == "" else { return false }

        let xcodeItem = FocusItem("Xcode", "ContextEngine.swift")
        _ = await appOnlyEngine.observe(xcodeItem, pid: 2002, bundleID: "com.apple.dt.Xcode", at: 10)
        let sCandidate = await appOnlyEngine.observe(xcodeItem, pid: 2002, bundleID: "com.apple.dt.Xcode", at: 10.8)
        guard sCandidate.candidate?.title == "ContextEngine.swift",
              sCandidate.candidate?.isCandidate == true,
              !sCandidate.justInterrupted else { return false }

        let s2 = await appOnlyEngine.observe(xcodeItem, pid: 2002, bundleID: "com.apple.dt.Xcode", at: 12.2)
        guard s2.justInterrupted,
              s2.current?.title == "ContextEngine.swift",
              s2.primaryReturn?.title == "Safari",
              s2.primaryReturn?.sourceApp == "Safari",
              s2.primaryReturn?.detail == "",
              s2.primaryReturn?.canReturn == true else { return false }

        guard let safariID = s2.primaryReturn?.id else { return false }
        let s3 = await appOnlyEngine.markResumed(safariID, at: 20)
        guard s3.current?.title == "Safari",
              s3.current?.sourceApp == "Safari",
              s3.current?.detail == "",
              s3.current?.isResumed == true else { return false }

        // 3. A → B → C 嵌套打断栈，回 B 后 primaryReturn 为 A、C 在 recent
        let stackEngine = ContextEngine(selfPID: ownPID, selfBundleID: ownBundle)
        let itemA = FocusItem("飞书", "确认付款期限")
        let itemB = FocusItem("飞书云文档", "校对上线公告")
        let itemC = FocusItem("Keynote", "修改周五演示")

        let stA = await stackEngine.observe(itemA, pid: 3001, bundleID: "com.lark.a", at: 0)
        guard let idA = stA.current?.id else { return false }

        _ = await stackEngine.observe(itemB, pid: 3002, bundleID: "com.lark.b", at: 10)
        let stB = await stackEngine.observe(itemB, pid: 3002, bundleID: "com.lark.b", at: 12.5)
        guard let idB = stB.current?.id,
              stB.justInterrupted,
              stB.primaryReturn?.id == idA else { return false }

        _ = await stackEngine.observe(itemC, pid: 3003, bundleID: "com.apple.iWork.Keynote", at: 20)
        let stC = await stackEngine.observe(itemC, pid: 3003, bundleID: "com.apple.iWork.Keynote", at: 22.5)
        guard let idC = stC.current?.id,
              stC.justInterrupted,
              stC.primaryReturn?.id == idB,
              stC.recent.map(\.id) == [idA] else { return false }

        let backToB = await stackEngine.markResumed(idB, at: 30)
        guard backToB.current?.id == idB,
              backToB.current?.isResumed == true,
              backToB.primaryReturn?.id == idA,
              backToB.recent.map(\.id) == [idC],
              !backToB.justInterrupted,
              await stackEngine.activeTaskID() == idB else { return false }

        // 4. markRestoreFailed 保留任务且附带失败原因，仅 discard 才移除
        let failedSnap = await stackEngine.markRestoreFailed(
            idA, failure: .tabOrTitleChanged, canFallbackToApp: true
        )
        guard failedSnap.revision > backToB.revision,
              failedSnap.primaryReturn?.id == idA,
              failedSnap.primaryReturn?.failure == .tabOrTitleChanged,
              failedSnap.primaryReturn?.canFallbackToApp == true else { return false }

        let clearedSnap = await stackEngine.clearFailure(idA)
        guard clearedSnap.primaryReturn?.id == idA,
              clearedSnap.primaryReturn?.failure == nil,
              clearedSnap.primaryReturn?.canFallbackToApp == false else { return false }

        let failedAgain = await stackEngine.markRestoreFailed(
            idA, failure: .windowClosed, canFallbackToApp: true
        )
        guard failedAgain.primaryReturn?.failure == .windowClosed else { return false }

        let afterDiscard = await stackEngine.discard(idA)
        guard !afterDiscard.allReturnable.contains(where: { $0.id == idA }),
              afterDiscard.primaryReturn?.id == idC else { return false }

        // 5. 跨应用单号 CK-123 同任务归并不触发 justInterrupted
        let ticketEngine = ContextEngine(selfPID: ownPID, selfBundleID: ownBundle)
        let ticketLark = FocusItem("飞书", "CK-123 排查登录跳转异常")
        let ticketXcode = FocusItem("Xcode", "CK-123 LoginCoordinator.swift")

        let t1 = await ticketEngine.observe(ticketLark, pid: 4001, bundleID: "com.lark.desktop", at: 0)
        guard let ticketID = t1.current?.id, !t1.justInterrupted else { return false }

        let t2 = await ticketEngine.observe(ticketXcode, pid: 4002, bundleID: "com.apple.dt.Xcode", at: 5)
        guard !t2.justInterrupted, t2.candidate == nil, t2.current?.id == ticketID else { return false }

        let t3 = await ticketEngine.observe(ticketXcode, pid: 4002, bundleID: "com.apple.dt.Xcode", at: 5.8)
        guard !t3.justInterrupted,
              t3.candidate == nil,
              t3.current?.id == ticketID,
              t3.current?.sourceApp == "Xcode",
              t3.primaryReturn == nil,
              t3.recent.isEmpty else { return false }

        let afterReset = await ticketEngine.reset()
        guard afterReset.current == nil,
              afterReset.primaryReturn == nil,
              afterReset.recent.isEmpty,
              await ticketEngine.activeTaskID() == nil else { return false }

        // 6. observeSignal：自身过滤、敏感过滤、暂态弹窗不打断、标题回退链与 locations 保留编辑态优先
        let signalEngine = ContextEngine(selfPID: ownPID, selfBundleID: ownBundle)

        let selfSig = await signalEngine.observeSignal(ContextSignal(
            timestamp: 0, pid: ownPID, bundleID: "com.other", appName: "Mokuku",
            windowTitle: "设置", trigger: .activation
        ))
        guard selfSig.current == nil, selfSig.structuralRevision == 0 else { return false }

        // windowTitle 为空时回退 documentHint
        let docFallback = await signalEngine.observeSignal(ContextSignal(
            timestamp: 1, pid: 5001, bundleID: "com.apple.dt.Xcode", appName: "Xcode",
            windowTitle: "", section: "侧边栏", documentHint: "CK-888 支付核对",
            isEdited: true, trigger: .activation
        ))
        guard let docTaskID = docFallback.current?.id,
              docFallback.current?.title == "CK-888 支付核对",
              docFallback.current?.displayTitle == "CK-888 支付核对",
              docFallback.current?.locations == [TaskLocation(app: "Xcode", label: "CK-888 支付核对", edited: true)],
              docFallback.structuralRevision == 1 else { return false }

        // 敏感信号视同 observe(nil)，不泄漏也不打断当前主线
        let afterSensitive = await signalEngine.observeSignal(ContextSignal(
            timestamp: 5, pid: 5099, bundleID: "com.1password.1password", appName: "1Password",
            windowTitle: "", isSensitive: true, trigger: .activation
        ))
        guard afterSensitive.current?.id == docTaskID,
              afterSensitive.primaryReturn == nil,
              afterSensitive.structuralRevision == docFallback.structuralRevision else { return false }

        // 暂态导出/打印弹窗保持当前任务原封不动
        let afterTransient = await signalEngine.observeSignal(ContextSignal(
            timestamp: 10, pid: 5001, bundleID: "com.apple.dt.Xcode", appName: "Xcode",
            windowTitle: "导出", isTransientDialog: true, trigger: .axWindow
        ))
        guard afterTransient.current?.id == docTaskID,
              afterTransient.primaryReturn == nil,
              afterTransient.structuralRevision == docFallback.structuralRevision else { return false }

        // 同任务 CK-888 新增 4 处非编辑态访问，应保留最多 4 处且优先保留编辑态 Xcode 位置
        let relatedDocs: [(String, String, Double)] = [
            ("Safari", "CK-888 接口文档1", 12),
            ("Chrome", "CK-888 接口文档2", 15),
            ("飞书", "CK-888 接口文档3", 18),
            ("Preview", "CK-888 接口文档4", 21)
        ]
        var locSnap = afterTransient
        for (app, title, ts) in relatedDocs {
            _ = await signalEngine.observeSignal(ContextSignal(
                timestamp: ts, pid: 5010, bundleID: "com.test.\(app)", appName: app,
                windowTitle: title, isEdited: false, trigger: .activation
            ))
            locSnap = await signalEngine.observeSignal(ContextSignal(
                timestamp: ts + 0.8, pid: 5010, bundleID: "com.test.\(app)", appName: app,
                windowTitle: title, isEdited: false, trigger: .heartbeat
            ))
        }
        guard locSnap.current?.id == docTaskID,
              let locs = locSnap.current?.locations,
              locs.count == 4,
              locs.contains(where: { $0.app == "Xcode" && $0.edited }),
              !locs.contains(where: { $0.label == "CK-888 接口文档1" }) else { return false }

        // windowTitle 与 documentHint 均为空时回退 section
        _ = await signalEngine.observeSignal(ContextSignal(
            timestamp: 30, pid: 5020, bundleID: "com.apple.Notes", appName: "备忘录",
            windowTitle: "", section: "周会纪要草稿", documentHint: "", trigger: .activation
        ))
        let secFallback = await signalEngine.observeSignal(ContextSignal(
            timestamp: 32.5, pid: 5020, bundleID: "com.apple.Notes", appName: "备忘录",
            windowTitle: "", section: "周会纪要草稿", documentHint: "", trigger: .heartbeat
        ))
        guard secFallback.current?.title == "周会纪要草稿",
              secFallback.primaryReturn?.id == docTaskID else { return false }

        // 7. applySemanticJudgment：陈旧防线、.newTask 润色不增 structuralRevision、.sameAsTask 合并、.temporarySideLook 退后
        let semEngine = ContextEngine(selfPID: ownPID, selfBundleID: ownBundle)
        let semA = await semEngine.observeSignal(ContextSignal(
            timestamp: 0, pid: 6001, bundleID: "com.lark.desktop", appName: "飞书",
            windowTitle: "Q4 上线发布排期确认文档", isEdited: true, trigger: .activation
        ))
        guard let semIDA = semA.current?.id else { return false }

        // 陈旧 baseRevision 静默忽略
        let staleIgnored = await semEngine.applySemanticJudgment(SemanticJudgment(
            targetTaskID: semIDA,
            baseRevision: semA.structuralRevision + 99,
            relation: .newTask,
            shortTitle: "上线排期",
            reason: "stale"
        ))
        guard staleIgnored.current?.shortTitle == nil,
              staleIgnored.revision == semA.revision else { return false }

        // 非法短标题（1 字或超 12 字）拒绝
        let tooShort = await semEngine.applySemanticJudgment(SemanticJudgment(
            targetTaskID: semIDA,
            baseRevision: semA.structuralRevision,
            relation: .newTask,
            shortTitle: "短",
            reason: "too short"
        ))
        let tooLong = await semEngine.applySemanticJudgment(SemanticJudgment(
            targetTaskID: semIDA,
            baseRevision: semA.structuralRevision,
            relation: .newTask,
            shortTitle: "这是一个超过十二个字的长标题啊",
            reason: "too long"
        ))
        guard tooShort.current?.shortTitle == nil,
              tooLong.current?.shortTitle == nil else { return false }

        // 合法 .newTask 润色：更新 displayTitle 与 reason，revision 自增但 structuralRevision 不变
        let polishedA = await semEngine.applySemanticJudgment(SemanticJudgment(
            targetTaskID: semIDA,
            baseRevision: semA.structuralRevision,
            relation: .newTask,
            shortTitle: "Q4上线排期",
            reason: "提炼核心议题"
        ))
        guard polishedA.current?.shortTitle == "Q4上线排期",
              polishedA.current?.displayTitle == "Q4上线排期",
              polishedA.current?.semanticReason == "提炼核心议题",
              polishedA.revision == semA.revision + 1,
              polishedA.structuralRevision == semA.structuralRevision else { return false }

        // 进入第二个窗口，由大模型判为 .sameAsTask 并合并回 semIDA
        _ = await semEngine.observeSignal(ContextSignal(
            timestamp: 10, pid: 6002, bundleID: "com.apple.Safari", appName: "Safari",
            windowTitle: "发布清单检查项", trigger: .activation
        ))
        let semB = await semEngine.observeSignal(ContextSignal(
            timestamp: 12.5, pid: 6002, bundleID: "com.apple.Safari", appName: "Safari",
            windowTitle: "发布清单检查项", trigger: .heartbeat
        ))
        guard let semIDB = semB.current?.id,
              semB.primaryReturn?.id == semIDA else { return false }

        let mergedByLLM = await semEngine.applySemanticJudgment(SemanticJudgment(
            targetTaskID: semIDB,
            baseRevision: semB.structuralRevision,
            relation: .sameAsTask,
            mergeIntoTaskID: semIDA,
            shortTitle: "Q4上线发布",
            reason: "同一上线流程"
        ))
        guard mergedByLLM.current?.id == semIDA,
              mergedByLLM.current?.displayTitle == "Q4上线发布",
              mergedByLLM.current?.sourceApp == "Safari",
              mergedByLLM.current?.locations.count == 2,
              mergedByLLM.primaryReturn == nil,
              mergedByLLM.structuralRevision == semB.structuralRevision + 1 else { return false }

        // 构造 A -> B -> C(临时分心)，.temporarySideLook 恢复 B 为 current、保留 A 为 primaryReturn、C 退到 recent
        _ = await semEngine.observeSignal(ContextSignal(
            timestamp: 20, pid: 6003, bundleID: "com.apple.dt.Xcode", appName: "Xcode",
            windowTitle: "PaymentService.swift", trigger: .activation
        ))
        let semRealB = await semEngine.observeSignal(ContextSignal(
            timestamp: 22.5, pid: 6003, bundleID: "com.apple.dt.Xcode", appName: "Xcode",
            windowTitle: "PaymentService.swift", trigger: .heartbeat
        ))
        guard let realBID = semRealB.current?.id,
              semRealB.primaryReturn?.id == semIDA else { return false }

        _ = await semEngine.observeSignal(ContextSignal(
            timestamp: 30, pid: 6004, bundleID: "com.tencent.xinWeChat", appName: "微信",
            windowTitle: "午饭吃什么群", trigger: .activation
        ))
        let semSideC = await semEngine.observeSignal(ContextSignal(
            timestamp: 32.5, pid: 6004, bundleID: "com.tencent.xinWeChat", appName: "微信",
            windowTitle: "午饭吃什么群", trigger: .heartbeat
        ))
        guard let sideCID = semSideC.current?.id,
              semSideC.primaryReturn?.id == realBID else { return false }

        let afterSideLook = await semEngine.applySemanticJudgment(SemanticJudgment(
            targetTaskID: sideCID,
            baseRevision: semSideC.structuralRevision,
            relation: .temporarySideLook,
            reason: "临时看群消息"
        ))
        guard afterSideLook.current?.id == realBID,
              afterSideLook.primaryReturn?.id == semIDA,
              afterSideLook.recent.map(\.id) == [sideCID],
              afterSideLook.structuralRevision == semSideC.structuralRevision + 1 else { return false }

        // 8. applyUserCorrection：用户纠偏永远高于大模型 + 同会话自动归并 + pastCompleted + currentIsDistraction
        let corrEngine = ContextEngine(selfPID: ownPID, selfBundleID: ownBundle)
        let corrA = await corrEngine.observeSignal(ContextSignal(
            timestamp: 0, pid: 7001, bundleID: "com.lark.desktop", appName: "飞书",
            windowTitle: "预算评审讨论", trigger: .activation
        ))
        guard let corrIDA = corrA.current?.id else { return false }

        _ = await corrEngine.observeSignal(ContextSignal(
            timestamp: 10, pid: 7002, bundleID: "com.apple.iWork.Numbers", appName: "Numbers",
            windowTitle: "财务模型表", isEdited: true, trigger: .activation
        ))
        let corrB = await corrEngine.observeSignal(ContextSignal(
            timestamp: 12.5, pid: 7002, bundleID: "com.apple.iWork.Numbers", appName: "Numbers",
            windowTitle: "财务模型表", isEdited: true, trigger: .heartbeat
        ))
        guard corrB.primaryReturn?.id == corrIDA else { return false }

        let userMerged = await corrEngine.applyUserCorrection(.sameAsPast, at: 15)
        guard userMerged.current?.id == corrIDA,
              userMerged.primaryReturn == nil,
              userMerged.current?.locations.count == 2,
              userMerged.structuralRevision == corrB.structuralRevision + 1 else { return false }

        // 用户纠偏后的任务拒绝大模型的结构变更
        let blockedLLM = await corrEngine.applySemanticJudgment(SemanticJudgment(
            targetTaskID: corrIDA,
            baseRevision: userMerged.structuralRevision,
            relation: .temporarySideLook,
            reason: "should be blocked"
        ))
        guard blockedLLM.current?.id == corrIDA,
              blockedLLM.structuralRevision == userMerged.structuralRevision else { return false }

        // 同会话中再次在 飞书/预算评审讨论 与 Numbers/财务模型表 间切换，自动归并不打断
        _ = await corrEngine.observeSignal(ContextSignal(
            timestamp: 20, pid: 7001, bundleID: "com.lark.desktop", appName: "飞书",
            windowTitle: "预算评审讨论", trigger: .activation
        ))
        let backToLark = await corrEngine.observeSignal(ContextSignal(
            timestamp: 20.8, pid: 7001, bundleID: "com.lark.desktop", appName: "飞书",
            windowTitle: "预算评审讨论", trigger: .heartbeat
        ))
        guard backToLark.current?.id == corrIDA, !backToLark.justInterrupted else { return false }

        _ = await corrEngine.observeSignal(ContextSignal(
            timestamp: 25, pid: 7002, bundleID: "com.apple.iWork.Numbers", appName: "Numbers",
            windowTitle: "财务模型表", trigger: .activation
        ))
        let autoMerged = await corrEngine.observeSignal(ContextSignal(
            timestamp: 28.0, pid: 7002, bundleID: "com.apple.iWork.Numbers", appName: "Numbers",
            windowTitle: "财务模型表", trigger: .heartbeat
        ))
        guard autoMerged.current?.id == corrIDA,
              autoMerged.primaryReturn == nil,
              !autoMerged.justInterrupted else { return false }

        // 切到新任务 C，测试 .pastCompleted 与 .currentIsDistraction
        _ = await corrEngine.observeSignal(ContextSignal(
            timestamp: 35, pid: 7003, bundleID: "com.apple.iWork.Keynote", appName: "Keynote",
            windowTitle: "季度汇报PPT", trigger: .activation
        ))
        let corrC = await corrEngine.observeSignal(ContextSignal(
            timestamp: 37.5, pid: 7003, bundleID: "com.apple.iWork.Keynote", appName: "Keynote",
            windowTitle: "季度汇报PPT", trigger: .heartbeat
        ))
        guard let corrIDC = corrC.current?.id,
              corrC.primaryReturn?.id == corrIDA else { return false }

        let afterPastDone = await corrEngine.applyUserCorrection(.pastCompleted, at: 40)
        guard afterPastDone.current?.id == corrIDC,
              afterPastDone.primaryReturn == nil,
              afterPastDone.recent.isEmpty,
              afterPastDone.structuralRevision == corrC.structuralRevision + 1 else { return false }

        // 进入分心任务 D，用 .currentIsDistraction 恢复 C
        _ = await corrEngine.observeSignal(ContextSignal(
            timestamp: 45, pid: 7004, bundleID: "com.apple.Safari", appName: "Safari",
            windowTitle: "热搜新闻榜单", trigger: .activation
        ))
        let corrD = await corrEngine.observeSignal(ContextSignal(
            timestamp: 47.5, pid: 7004, bundleID: "com.apple.Safari", appName: "Safari",
            windowTitle: "热搜新闻榜单", trigger: .heartbeat
        ))
        guard corrD.primaryReturn?.id == corrIDC else { return false }

        let afterDistraction = await corrEngine.applyUserCorrection(.currentIsDistraction, at: 50)
        guard afterDistraction.current?.id == corrIDC,
              afterDistraction.primaryReturn == nil,
              afterDistraction.recent.isEmpty,
              afterDistraction.structuralRevision == corrD.structuralRevision + 1 else { return false }

        // 无 primaryReturn 时 .currentIsDistraction 仅移除 current
        let afterRemoveLast = await corrEngine.applyUserCorrection(.currentIsDistraction, at: 55)
        guard afterRemoveLast.current == nil,
              afterRemoveLast.primaryReturn == nil,
              afterRemoveLast.structuralRevision == afterDistraction.structuralRevision + 1 else { return false }

        // 9. V2.2 飞书深度优化 + 打断源过滤 + 本地规则接管 + 连续专注与切窗频次度量
        let v22Engine = ContextEngine(selfPID: ownPID, selfBundleID: ownBundle)
        let workA = await v22Engine.observeSignal(ContextSignal(
            timestamp: 0, pid: 8001, bundleID: "com.apple.dt.Xcode", appName: "Xcode",
            windowTitle: "MokukuThread.swift", trigger: .activation
        ))
        guard let workAID = workA.current?.id, workA.current?.title == "MokukuThread.swift" else { return false }

        // 通知中心、Raycast、飞书空壳窗口均不污染当前主线
        let afterNotif = await v22Engine.observeSignal(ContextSignal(
            timestamp: 4, pid: 8099, bundleID: "com.apple.notificationcenterui", appName: "通知中心",
            windowTitle: "新消息", trigger: .activation
        ))
        let afterRaycast = await v22Engine.observeSignal(ContextSignal(
            timestamp: 6, pid: 8098, bundleID: "com.raycast.macos", appName: "Raycast",
            windowTitle: "", trigger: .activation
        ))
        let afterFeishuShell = await v22Engine.observeSignal(ContextSignal(
            timestamp: 9, pid: 8097, bundleID: "com.electron.lark", appName: "飞书",
            windowTitle: "(7) 飞书", section: "消息", clues: ["未读", "搜索"], trigger: .activation
        ))
        guard afterNotif.current?.id == workAID,
              afterRaycast.current?.id == workAID,
              afterFeishuShell.current?.id == workAID else { return false }

        // 飞书带线索群聊准确抽出「青屿合同评审群」并标记为 quickChat，保护原主线
        _ = await v22Engine.observeSignal(ContextSignal(
            timestamp: 12, pid: 8097, bundleID: "com.electron.lark", appName: "飞书",
            windowTitle: "(12) 飞书", section: "消息", clues: ["全部", "青屿合同评审群", "搜索"], trigger: .activation
        ))
        let feishuGroup = await v22Engine.observeSignal(ContextSignal(
            timestamp: 14.5, pid: 8097, bundleID: "com.electron.lark", appName: "飞书",
            windowTitle: "(12) 飞书", section: "消息", clues: ["全部", "青屿合同评审群", "搜索"], trigger: .heartbeat
        ))
        guard feishuGroup.current?.title == "青屿合同评审群",
              feishuGroup.primaryReturn?.id == workAID,
              feishuGroup.lastInterruptionKind == .quickChat,
              feishuGroup.lastSceneTag == "飞书·消息" else { return false }

        // 本地学到的分应用省流规则（忽略空白页 + 清洗标题）优先于原始标题
        let ignoredByRule = await v22Engine.observeSignal(
            ContextSignal(timestamp: 18, pid: 8002, bundleID: "com.google.Chrome", appName: "Google Chrome", windowTitle: "新标签页 - Google Chrome", trigger: .activation),
            localRule: AppliedRuleResult(cleanedTitle: "", shouldIgnore: true, ruleID: "com.google.chrome", confidence: 0.9)
        )
        guard ignoredByRule.current?.title == "青屿合同评审群" else { return false }

        _ = await v22Engine.observeSignal(
            ContextSignal(timestamp: 20, pid: 8002, bundleID: "com.google.Chrome", appName: "Google Chrome", windowTitle: "(2) Q4 架构评审 - Personal - Google Chrome", trigger: .activation),
            localRule: AppliedRuleResult(cleanedTitle: "Q4 架构评审", shouldIgnore: false, ruleID: "com.google.chrome", confidence: 0.9)
        )
        let cleanedByRule = await v22Engine.observeSignal(
            ContextSignal(timestamp: 22.5, pid: 8002, bundleID: "com.google.Chrome", appName: "Google Chrome", windowTitle: "(2) Q4 架构评审 - Personal - Google Chrome", trigger: .heartbeat),
            localRule: AppliedRuleResult(cleanedTitle: "Q4 架构评审", shouldIgnore: false, ruleID: "com.google.chrome", confidence: 0.9)
        )
        guard cleanedByRule.current?.title == "Q4 架构评审" else { return false }

        let metrics = await v22Engine.focusMetrics(at: 52.5)
        guard metrics.taskID == cleanedByRule.current?.id,
              abs(metrics.continuousSeconds - 30.0) < 0.1,
              metrics.rapidSwitchCount2Min == 2 else { return false }

        // 10. V2.3 高风险锚点防沉海护航 + 淘汰任务暴露
        let v23Engine = ContextEngine(selfPID: ownPID, selfBundleID: ownBundle)
        let anchorSnap = await v23Engine.observeSignal(ContextSignal(
            timestamp: 0, pid: 9001, bundleID: "com.apple.dt.Xcode", appName: "Xcode",
            windowTitle: "CoreArchitecture.swift", trigger: .activation
        ))
        guard let anchorID = anchorSnap.current?.id else { return false }
        await v23Engine.setAnchorProtected(true, taskID: anchorID)

        // 连续切入 2 个临时杂窗后，受保护锚点仍稳居 primaryReturn
        _ = await v23Engine.observeSignal(ContextSignal(timestamp: 5, pid: 9002, bundleID: "com.apple.Safari", appName: "Safari", windowTitle: "杂窗一号", trigger: .activation))
        _ = await v23Engine.observeSignal(ContextSignal(timestamp: 8, pid: 9002, bundleID: "com.apple.Safari", appName: "Safari", windowTitle: "杂窗一号", trigger: .heartbeat))
        _ = await v23Engine.observeSignal(ContextSignal(timestamp: 12, pid: 9003, bundleID: "com.apple.Preview", appName: "Preview", windowTitle: "杂窗二号", trigger: .activation))
        let stillProtected = await v23Engine.observeSignal(ContextSignal(timestamp: 15, pid: 9003, bundleID: "com.apple.Preview", appName: "Preview", windowTitle: "杂窗二号", trigger: .heartbeat))
        guard stillProtected.primaryReturn?.id == anchorID else { return false }

        // 回归原主线后自动解除保护
        let resumedAnchor = await v23Engine.markResumed(anchorID, at: 20)
        guard resumedAnchor.current?.id == anchorID else { return false }
        // 连续压入 14 个新任务触发 maxHistory(12) 淘汰，校验 drainEvictedInterruptedTasks
        for idx in 1...14 {
            let t = Double(30 + idx * 10)
            _ = await v23Engine.observeSignal(ContextSignal(timestamp: t, pid: 9100 + pid_t(idx), bundleID: "com.test.t\(idx)", appName: "App\(idx)", windowTitle: "Task\(idx)", trigger: .activation))
            _ = await v23Engine.observeSignal(ContextSignal(timestamp: t + 3, pid: 9100 + pid_t(idx), bundleID: "com.test.t\(idx)", appName: "App\(idx)", windowTitle: "Task\(idx)", trigger: .heartbeat))
        }
        let evicted = await v23Engine.drainEvictedInterruptedTasks()
        guard !evicted.isEmpty,
              evicted.allSatisfy({ $0.wasInterrupted }),
              await v23Engine.drainEvictedInterruptedTasks().isEmpty else {
            return false
        }

        return true
    }
}
