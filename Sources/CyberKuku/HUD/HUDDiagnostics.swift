import AppKit
import ApplicationServices

/// 只在主动启动的短时诊断中工作，回放不会激活窗口。
@MainActor
final class HUDDiagnostics: NSObject, ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var file: URL?
    @Published var confirmRemoval = false
    @Published var replayIndex = 0
    @Published var replay: HUDReplay?
    @Published var sectionExpanded = false

    private let store = DiagnosticStore()
    private let probe = DiagnosticProbe()
    private var worker: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var indicator: NSStatusItem?
    private var stream: AsyncStream<HUDObservation>.Continuation?
    private var began = 0.0
    private var generation = 0
    private var paused = Set<String>()
    private var processes: [pid_t:String] = [:]
    private var pasteboard: Int?
    private var elapsed: Int { max(0, Int((ProcessInfo.processInfo.systemUptime - began) * 1000)) }
    private var stopped = false

    func start(titles: Bool, seconds: Int = 900, completion: ((Bool) -> Void)? = nil) {
        guard !running, !busy, (1...900).contains(seconds) else { return }
        busy = true
        stopped = false
        status = "准备记录…"
        replay = nil
        worker = Task {
            var success = false
            do {
                file = try await store.start()
                if !stopped { try await record(seconds:seconds, titles:titles) }
                try await store.finish()
                success = true
            } catch {
                try? await store.finish()
                status = "诊断记录中断，请检查磁盘空间和目录权限。"
            }
            tearDown()
            await probe.reset()
            running = false
            busy = false
            worker = nil
            completion?(success)
        }
    }

    private func record(seconds: Int, titles: Bool) async throws {
        // 仅有每秒一次和切换前台应用等低频事件。限时、限总条数，不覆盖锁屏或误判标记。
        let (events, sink) = AsyncStream.makeStream(of: HUDObservation.self)
        stream = sink
        began = ProcessInfo.processInfo.systemUptime
        let deadline = Date().addingTimeInterval(TimeInterval(seconds))
        running = true
        busy = false
        installObservers()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        indicator = item
        item.button?.title = "● HUD"
        item.button?.toolTip = "停止 CyberKuku 诊断记录"
        item.button?.target = self
        item.button?.action = #selector(stop)
        timer = Task { [weak self] in
            while !Task.isCancelled {
                guard Date() < deadline else { self?.stop(); return }
                self?.event("tick")
                try? await Task.sleep(for:.seconds(1))
            }
        }

        var seq = 0
        var engine = DiagnosticEngine()
        var last: HUDVerdict?
        var lastTrusted = AXIsProcessTrusted()
        for await initial in events {
            if stopped || Date() >= deadline || elapsed >= seconds * 1000 { break }
            var entry = initial
            if entry.kind == "tick" || entry.kind == "activation" {
                let trusted = AXIsProcessTrusted()
                if !paused.isEmpty { continue }
                if titles && trusted != lastTrusted {
                    lastTrusted = trusted
                    entry = HUDObservation(ms:initial.ms, kind:"gap", status:"permissionChanged")
                } else {
                    entry = await sample(entry, titles:titles)
                    if stopped || !paused.isEmpty || Date() >= deadline { continue }
                }
            }
            if stopped || Date() >= deadline { break }
            if entry.kind == "gap" {
                await probe.reset()
                processes.removeAll()
                pasteboard = nil
            }
            seq += 1
            let decision = engine.consume(entry)
            try await store.append(HUDRecord(seq:seq,event:entry,decision:decision))
            if last != decision || entry.kind != "sample" {
                // 控制台不输出任务标题、控件标签和窗口内容。
                NSLog("HUD #%ld +%ldms %@ %@ %@ %@", seq, entry.ms, entry.kind, entry.window, entry.status, decision.reason)
            }
            last = decision
            let remaining = max(0,seconds - elapsed / 1000)
            let detail = !paused.isEmpty ? "暂停" : !titles ? "仅应用" : !lastTrusted ? "辅助功能未授权，仅应用" : "含可读窗口标题"
            status = String(format:"还剩 %02d:%02d · %d 条 · %@", remaining / 60, remaining % 60, seq, detail)
        }
        status = "已停止 · \(seq) 条事件"
    }

    private func sample(_ trigger: HUDObservation, titles: Bool) async -> HUDObservation {
        guard let app = NSWorkspace.shared.frontmostApplication, app.activationPolicy == .regular,
              app.bundleIdentifier != Bundle.main.bundleIdentifier, app.processIdentifier != getpid(),
              let name = app.localizedName else {
            return HUDObservation(ms:trigger.ms,kind:"ignored",status:"notWorkWindow")
        }
        let pid = app.processIdentifier
        if trigger.kind == "activation" && !trigger.app.isEmpty && trigger.app != HUDObservation.clean(name) { return trigger }
        let before = elapsed
        if before - trigger.ms > 600 { return HUDObservation(ms:trigger.ms, kind:"ignored", status:"stale") }
        let token = generation
        let active = [CGEventType.keyDown, .scrollWheel, .leftMouseDown, .leftMouseDragged, .rightMouseDown]
            .contains { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType:$0) < 1.25 }
        let count = NSPasteboard.general.changeCount
        let changed = pasteboard.map { $0 != count } ?? false
        pasteboard = count
        let p = await probe.read(pid:pid, allowTitles:titles)
        guard token == generation, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            return HUDObservation(ms:trigger.ms,kind:"ignored",app:HUDObservation.clean(name),status:"focusChanged")
        }
        if processes[pid] == nil { processes[pid] = "P\(processes.count + 1)" }
        return HUDObservation(ms:trigger.ms,kind:"sample",app:HUDObservation.clean(name),window:p.window,
                              title:HUDObservation.clean(p.title),section:HUDObservation.clean(p.section),role:p.role,
                              edited:p.edited,status:p.status,active:active,source:trigger.kind,latencyMS:elapsed-before,
                              pasteboardChanged:changed,process:processes[pid] ?? "",
                              editKnown:p.editKnown,titleStatus:p.titleStatus,sampledMS:before)
    }

    func event(_ kind:String, status:String = "", app:String = "", operation:Int? = nil, target:Int? = nil) {
        guard running, !stopped, paused.isEmpty || kind == "gap" else { return }
        stream?.yield(HUDObservation(ms:elapsed,kind:kind,app:app,status:status,operation:operation,target:target))
    }
    func markMistake() { event("marker", status:"wrongPrediction") }

    @objc func stop() {
        guard worker != nil else { return }
        stopped = true
        busy = true
        stream?.finish()
        timer?.cancel()
    }

    private func installObservers() {
        let center = NSWorkspace.shared.notificationCenter
        for notification in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.willSleepNotification,
                             NSWorkspace.didWakeNotification, NSWorkspace.screensDidSleepNotification,
                             NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidResignActiveNotification,
                             NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector:#selector(receive(_:)), name:notification, object:nil)
        }
        for name in ["com.apple.screenIsLocked","com.apple.screenIsUnlocked"] {
            DistributedNotificationCenter.default().addObserver(self, selector:#selector(receive(_:)),
                                                                 name:Notification.Name(name), object:nil)
        }
    }

    @objc private func receive(_ note: Notification) {
        switch note.name {
        case NSWorkspace.didActivateApplicationNotification:
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            generation += 1
            event("activation",app:HUDObservation.clean(app?.localizedName ?? ""))
            return
        case NSWorkspace.willSleepNotification: paused.insert("sleep")
        case NSWorkspace.didWakeNotification: paused.remove("sleep")
        case NSWorkspace.screensDidSleepNotification: paused.insert("display")
        case NSWorkspace.screensDidWakeNotification: paused.remove("display")
        case NSWorkspace.sessionDidResignActiveNotification: paused.insert("inactive")
        case NSWorkspace.sessionDidBecomeActiveNotification: paused.remove("inactive")
        case Notification.Name("com.apple.screenIsLocked"): paused.insert("locked")
        case Notification.Name("com.apple.screenIsUnlocked"): paused.remove("locked")
        default: return
        }
        generation += 1
        event("gap",status:paused.isEmpty ? "resume" : "paused")
    }

    private func tearDown() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        if let indicator { NSStatusBar.system.removeStatusItem(indicator) }
        indicator = nil
        timer?.cancel()
        timer = nil
        stream = nil
        processes.removeAll()
        paused.removeAll()
        pasteboard = nil
    }

    func loadLatest() {
        guard !running, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                file = try await store.latest()
                guard let file else { status = "还没有诊断记录。"; return }
                let records = try await store.load(file)
                let result = await Task.detached { HUDReplay(records) }.value
                status = result.summary
                replayIndex = 0
                replay = result
            } catch { status = "无法回放，请检查版本或日志是否完整。" }
        }
    }

    func removeAll() {
        guard !running, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await store.removeAll()
                file = nil
                replay = nil
                status = "诊断记录已清空。"
            } catch { status = "未能清空所有记录。" }
        }
    }
}
